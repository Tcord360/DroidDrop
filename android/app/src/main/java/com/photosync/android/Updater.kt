package com.photosync.android

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.util.Log
import androidx.core.app.NotificationCompat
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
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
        val out = File(dir, "DroidDrop-update.apk")
        val c = URL("${BuildConfig.UPDATE_BASE}/DroidDrop-android.apk").openConnection() as HttpURLConnection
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

    /**
     * Android only installs an update over the current app if both are signed with
     * the same key. Cloud builds without the signing secret use a new key each time.
     */
    @Suppress("DEPRECATION")
    fun sameSigner(context: Context, apk: File): Boolean {
        val pm = context.packageManager
        return try {
            if (Build.VERSION.SDK_INT >= 28) {
                val flag = PackageManager.GET_SIGNING_CERTIFICATES
                val new = pm.getPackageArchiveInfo(apk.path, flag)?.signingInfo?.apkContentsSigners ?: return false
                val mine = pm.getPackageInfo(context.packageName, flag).signingInfo?.apkContentsSigners ?: return false
                new.map { it.toCharsString() }.toSet() == mine.map { it.toCharsString() }.toSet()
            } else {
                val flag = PackageManager.GET_SIGNATURES
                val new = pm.getPackageArchiveInfo(apk.path, flag)?.signatures ?: return false
                val mine = pm.getPackageInfo(context.packageName, flag).signatures ?: return false
                new.map { it.toCharsString() }.toSet() == mine.map { it.toCharsString() }.toSet()
            }
        } catch (e: Exception) {
            false
        }
    }

    /** Copies the APK to the Downloads folder so it survives uninstalling this app. */
    fun saveToDownloads(context: Context, apk: File): Boolean {
        if (Build.VERSION.SDK_INT < 29) return false
        val values = ContentValues().apply {
            put(android.provider.MediaStore.Downloads.DISPLAY_NAME, "DroidDrop-android.apk")
            put(android.provider.MediaStore.Downloads.MIME_TYPE, "application/vnd.android.package-archive")
        }
        val uri = context.contentResolver.insert(android.provider.MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
            ?: return false
        return runCatching {
            context.contentResolver.openOutputStream(uri)!!.use { out -> apk.inputStream().use { it.copyTo(out) } }
        }.isSuccess
    }

    fun openReleasePage(context: Context) {
        context.startActivity(
            Intent(Intent.ACTION_VIEW, Uri.parse("https://github.com/Tcord360/DroidDrop/releases/tag/latest"))
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        )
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

    /** What the running installation waits for; see [UpdateReceiver]. */
    @Volatile private var answer: CompletableDeferred<String>? = null

    /**
     * Installs the update and returns what to tell the person if it isn't done by itself. When it is,
     * Android stops the app before this returns, and [UpdateReceiver] in the new version says so.
     *
     * From Android 12 on, an app may update itself without Android's own installer window, which has
     * the phone's colors instead of ours. If Android wants to ask anyway, that window still opens.
     */
    suspend fun install(context: Context, apk: File, build: Int): String {
        val result = CompletableDeferred<String>().also { answer = it }
        withContext(Dispatchers.IO) {
            val installer = context.packageManager.packageInstaller
            installer.mySessions.forEach { runCatching { installer.abandonSession(it.sessionId) } }
            val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
            params.setAppPackageName(context.packageName)
            params.setSize(apk.length())
            if (Build.VERSION.SDK_INT >= 31) params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
            val id = installer.createSession(params)
            try {
                installer.openSession(id).use { session ->
                    session.openWrite("DroidDrop.apk", 0, apk.length()).use { out ->
                        apk.inputStream().use { it.copyTo(out) }
                        session.fsync(out)
                    }
                    memory(context).edit().putInt(INSTALLING, build).commit()
                    // Android fills in how it went, so the intent has to be mutable. It names our own receiver.
                    val mutable = if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0
                    val report = PendingIntent.getBroadcast(context, id, Intent(context, UpdateReceiver::class.java).setAction(REPORT),
                        PendingIntent.FLAG_UPDATE_CURRENT or mutable)
                    session.commit(report.intentSender)
                }
            } catch (e: Exception) {
                runCatching { installer.abandonSession(id) }
                throw e
            }
        }
        return result.await()
    }

    internal fun reported(context: Context, intent: Intent) {
        when (val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)) {
            PackageInstaller.STATUS_SUCCESS -> Unit
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                @Suppress("DEPRECATION") val ask = intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)
                val opened = ask != null && runCatching { context.startActivity(ask.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }.isSuccess
                answer?.complete(if (opened) "Confirm the update in the window that opens." else "Android didn't open its installer. Tap Update to try again.")
            }
            else -> {
                Log.w("Updater", "Not installed: $status ${intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)}")
                memory(context).edit().remove(INSTALLING).apply()
                answer?.complete(when (status) {
                    PackageInstaller.STATUS_FAILURE_ABORTED -> "The update was cancelled."
                    PackageInstaller.STATUS_FAILURE_BLOCKED -> "This phone blocked the update."
                    PackageInstaller.STATUS_FAILURE_STORAGE -> "There isn't enough free storage for the update."
                    else -> "Android couldn't install the update. Tap Update to try again."
                })
            }
        }
    }

    /** The app closed for the update and Android doesn't let it open itself again, so a notification does. */
    internal fun replaced(context: Context) {
        val build = memory(context).getInt(INSTALLING, 0)
        memory(context).edit().remove(INSTALLING).apply()
        File(context.cacheDir, "updates").listFiles()?.forEach { it.delete() }
        if (build != currentBuild) return
        val nm = context.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(CHANNEL, "Updates", NotificationManager.IMPORTANCE_HIGH))
        val note = NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.sym_download)
            .setContentTitle("DroidDrop is updated")
            .setContentText("Version ${BuildConfig.VERSION_NAME}. Tap to open.")
            .setAutoCancel(true)
            .setTimeoutAfter(10 * 60_000L)
            .setContentIntent(PendingIntent.getActivity(context, 5, Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
            .build()
        runCatching { nm.notify("update", 1, note) }.onFailure { Log.w("Updater", "No notification: $it") }
    }

    /** The person opened the app themselves. */
    fun seen(context: Context) = context.getSystemService(NotificationManager::class.java).cancel("update", 1)

    private fun memory(context: Context) = context.getSharedPreferences("updater", Context.MODE_PRIVATE)

    private const val INSTALLING = "installing"
    private const val CHANNEL = "updates"
    internal const val REPORT = "com.photosync.android.UPDATE_REPORT"
}

/** Hears from Android how an update went, and in the new version that it's there. */
class UpdateReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            Updater.REPORT -> Updater.reported(context, intent)
            Intent.ACTION_MY_PACKAGE_REPLACED -> Updater.replaced(context)
        }
    }
}
