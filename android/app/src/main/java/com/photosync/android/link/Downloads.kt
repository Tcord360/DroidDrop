package com.photosync.android.link

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.util.Log
import android.webkit.MimeTypeMap
import androidx.core.app.NotificationCompat
import androidx.core.content.FileProvider
import com.photosync.android.R
import java.io.File
import java.io.IOException
import java.io.OutputStream

/** Files from the Mac: saved in Download/DroidDrop, with a notification that opens them. */
object Downloads {
    private const val CHANNEL = "files"

    fun mimeOf(name: String): String =
        MimeTypeMap.getSingleton().getMimeTypeFromExtension(name.substringAfterLast('.', "").lowercase()) ?: "application/octet-stream"

    fun target(context: Context, name: String): FileReceiver.Target =
        if (Build.VERSION.SDK_INT >= 29) shared(context, name) else private(context, name)

    private fun shared(context: Context, name: String): FileReceiver.Target {
        if (Build.VERSION.SDK_INT < 29) throw IOException("Not on this Android version")
        val resolver = context.contentResolver
        val values = ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, name)
            put(MediaStore.Downloads.MIME_TYPE, mimeOf(name))
            put(MediaStore.Downloads.RELATIVE_PATH, "${Environment.DIRECTORY_DOWNLOADS}/DroidDrop")
            put(MediaStore.Downloads.IS_PENDING, 1) // hidden from other apps until it's complete
        }
        val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values) ?: throw IOException("Downloads isn't available")
        return object : FileReceiver.Target {
            override val output: OutputStream =
                resolver.openOutputStream(uri)?.buffered() ?: throw IOException("Downloads isn't available")
            override fun finish() {
                resolver.update(uri, ContentValues().apply { put(MediaStore.Downloads.IS_PENDING, 0) }, null, null)
                announce(context, name, uri)
            }
            override fun abandon() { resolver.delete(uri, null, null) }
        }
    }

    /** Before Android 10 the shared folder needs a permission of its own; the app's own folder doesn't. */
    private fun private(context: Context, name: String): FileReceiver.Target {
        val dir = context.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS) ?: throw IOException("Storage isn't available")
        var file = File(dir, name)
        var n = 2
        while (file.exists()) file = File(dir, "${name.substringBeforeLast('.')} (${n++})" + name.substringAfterLast('.', "").let { if (it.isEmpty()) "" else ".$it" })
        return object : FileReceiver.Target {
            override val output: OutputStream = file.outputStream().buffered()
            override fun finish() = announce(context, name, FileProvider.getUriForFile(context, "${context.packageName}.files", file))
            override fun abandon() { file.delete() }
        }
    }

    private fun announce(context: Context, name: String, uri: Uri) {
        val nm = context.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(CHANNEL, "Files from your Mac", NotificationManager.IMPORTANCE_DEFAULT))
        val open = Intent(Intent.ACTION_VIEW).setDataAndType(uri, mimeOf(name))
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        val id = uri.hashCode()
        val n = NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.ic_link)
            .setContentTitle(name)
            .setContentText(if (Build.VERSION.SDK_INT >= 29) "From your Mac, in Download › DroidDrop" else "From your Mac. Tap to open.")
            .setAutoCancel(true)
            .setContentIntent(PendingIntent.getActivity(context, id, Intent.createChooser(open, name).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
            .build()
        runCatching { nm.notify("file", id, n) }.onFailure { Log.w("Link", "No notification: $it") }
    }
}
