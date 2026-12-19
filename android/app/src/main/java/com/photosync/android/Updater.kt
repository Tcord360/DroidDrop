package com.photosync.android

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL

/**
 * Checks the "latest" GitHub release and installs a newer APK over this one.
 * Android keeps all app data (pairing, settings, sync history) when an app is
 * updated with the same signing key, so nothing is lost.
 */
object Updater {
    data class Release(val build: Int, val commit: String)

    val currentBuild: Int get() = BuildConfig.VERSION_CODE

    fun fetchLatest(): Release {
        val c = URL("${BuildConfig.UPDATE_BASE}/version.json").openConnection() as HttpURLConnection
        c.connectTimeout = 10_000
        c.readTimeout = 20_000
        c.useCaches = false
        try {
            if (c.responseCode == 404) throw IOException("No release has been published yet")
            if (c.responseCode !in 200..299) throw IOException("GitHub replied ${c.responseCode}")
            val j = JSONObject(c.inputStream.bufferedReader().use { it.readText() })
            return Release(j.getInt("build"), j.optString("commit"))
        } finally {
            c.disconnect()
        }
    }

    /** Downloads the APK into the app's cache; reports progress 0..1. */
    fun download(context: Context, onProgress: (Float) -> Unit): File {
        val dir = File(context.cacheDir, "updates").apply { mkdirs() }
        dir.listFiles()?.forEach { it.delete() }
        val out = File(dir, "PhotoSync-update.apk")
        val c = URL("${BuildConfig.UPDATE_BASE}/PhotoSync-android.apk").openConnection() as HttpURLConnection
        c.connectTimeout = 10_000
        c.readTimeout = 60_000
        try {
            if (c.responseCode !in 200..299) throw IOException("Download failed (${c.responseCode})")
            val total = c.contentLengthLong
            c.inputStream.use { input ->
                out.outputStream().use { output ->
                    val buf = ByteArray(64 * 1024)
                    var done = 0L
                    while (true) {
                        val n = input.read(buf)
                        if (n < 0) break
                        output.write(buf, 0, n)
                        done += n
                        if (total > 0) onProgress(done / total.toFloat())
                    }
                }
            }
        } finally {
            c.disconnect()
        }
        return out
    }

    /** True if Android lets this app install updates (a one-time switch in Settings). */
    fun canInstall(context: Context): Boolean =
        Build.VERSION.SDK_INT < 26 || context.packageManager.canRequestPackageInstalls()

    fun openInstallPermissionSettings(context: Context) {
        if (Build.VERSION.SDK_INT >= 26) {
            context.startActivity(
                Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${context.packageName}"))
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            )
        }
    }

    /** Opens Android's installer, which asks the user to confirm the update. */
    fun install(context: Context, apk: File) {
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.files", apk)
        context.startActivity(
            Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, "application/vnd.android.package-archive")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        )
    }
}
