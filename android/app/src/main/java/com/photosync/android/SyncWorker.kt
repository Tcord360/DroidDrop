package com.photosync.android

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.content.res.AssetFileDescriptor
import android.os.Build
import android.provider.MediaStore
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import androidx.work.*
import com.photosync.android.cable.Cable
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.IOException
import java.util.concurrent.TimeUnit

/**
 * Does the actual sync: find the Mac, work out what it is missing, upload it.
 * Runs through WorkManager so it survives the app being closed.
 */
class SyncWorker(ctx: Context, params: WorkerParameters) : CoroutineWorker(ctx, params) {

    companion object {
        const val NOW = "sync-now"
        const val PERIODIC = "sync-periodic"
        const val INSTANT = "sync-instant"
        const val KEY_INSTANT = "instant"
        const val KEY_SHARED = "sharedManifest"
        const val TAG_MANUAL = "manual"
        const val KEY_DONE = "done"
        const val KEY_TOTAL = "total"
        const val KEY_STAGE = "stage"
        const val KEY_WAKE_WINDOW = "wakeWindow"
        const val KEY_CABLE = "cable"
        private const val CHANNEL = "sync"
        /** Only one sync at a time, whether manual, automatic or for a Mac wake-up. */
        private val running = java.util.concurrent.atomic.AtomicBoolean(false)
        /** Whether something is syncing right now. */
        val isRunning: Boolean get() = running.get()
        private const val NOTIF_ID = 42

        private fun constraints(prefs: Prefs) = Constraints.Builder()
            .setRequiredNetworkType(if (prefs.wifiOnly) NetworkType.UNMETERED else NetworkType.CONNECTED)
            .build()

        /** [cable]: the cable was just plugged in, so there's no need to wait for Wi-Fi. */
        fun syncNow(context: Context, expedited: Boolean = false, wakeWindow: Boolean = false, cable: Boolean = false) {
            val req = OneTimeWorkRequestBuilder<SyncWorker>()
                .setInputData(workDataOf(KEY_WAKE_WINDOW to wakeWindow, KEY_CABLE to cable))
                .apply { if (!wakeWindow && !cable) addTag(TAG_MANUAL) }
                .setConstraints(if (Cable.isUp) Constraints.NONE else constraints(Prefs(context)))
                .apply { if (expedited) setExpedited(OutOfQuotaPolicy.RUN_AS_NON_EXPEDITED_WORK_REQUEST) }
                .build()
            WorkManager.getInstance(context).enqueueUniqueWork(NOW, ExistingWorkPolicy.KEEP, req)
        }

        /** (Re)schedules or cancels the background sync to match the current settings. */
        /**
         * Arms a one-shot sync that Android starts when a new photo or video appears.
         * Each run re-arms it (appended, so a running sync isn't interrupted).
         */
        fun armInstant(context: Context, policy: ExistingWorkPolicy = ExistingWorkPolicy.KEEP) {
            val prefs = Prefs(context)
            val wm = WorkManager.getInstance(context)
            if (!prefs.instantUpload || !prefs.isPaired) {
                wm.cancelUniqueWork(INSTANT)
                return
            }
            val delay = java.time.Duration.ofSeconds(prefs.instantDelaySeconds.toLong())
            val constraints = Constraints.Builder()
                // Traffic to a Mac on the phone's hotspot uses no mobile data, so with the hotspot
                // option on, don't wait for Wi-Fi; the sync itself checks it won't use mobile data.
                .setRequiredNetworkType(when {
                    prefs.hotspotFallback -> NetworkType.NOT_REQUIRED
                    prefs.wifiOnly -> NetworkType.UNMETERED
                    else -> NetworkType.CONNECTED
                })
                .addContentUriTrigger(android.provider.MediaStore.Images.Media.EXTERNAL_CONTENT_URI, true)
                .apply {
                    if (prefs.includeVideos) addContentUriTrigger(android.provider.MediaStore.Video.Media.EXTERNAL_CONTENT_URI, true)
                }
                // Wait this long after the latest change, so a burst of shots goes in one go.
                .setTriggerContentUpdateDelay(delay)
                .setTriggerContentMaxDelay(delay.plusSeconds(10))
                .build()
            val req = OneTimeWorkRequestBuilder<SyncWorker>()
                .setConstraints(constraints)
                .setInputData(workDataOf(KEY_INSTANT to true))
                .build()
            wm.enqueueUniqueWork(INSTANT, policy, req)
        }

        fun schedule(context: Context) {
            val prefs = Prefs(context)
            val wm = WorkManager.getInstance(context)
            WakeWindowScheduler.schedule(context)
            armInstant(context)
            if (!prefs.autoSync || !prefs.isPaired) {
                wm.cancelUniqueWork(PERIODIC)
                return
            }
            val req = PeriodicWorkRequestBuilder<SyncWorker>(30, TimeUnit.MINUTES)
                .setConstraints(constraints(prefs).let {
                    Constraints.Builder()
                        .setRequiredNetworkType(it.requiredNetworkType)
                        .setRequiresBatteryNotLow(true)
                        .build()
                })
                .build()
            wm.enqueueUniquePeriodicWork(PERIODIC, ExistingPeriodicWorkPolicy.UPDATE, req)
        }
    }

    private val prefs = Prefs(applicationContext)

    /** A sync the user is waiting for: a new photo, a shared photo or "Sync now" (not the 30-minute check). */
    private val onDemand: Boolean
        get() = inputData.getBoolean(KEY_INSTANT, false) || inputData.getString(KEY_SHARED) != null ||
            tags.contains(TAG_MANUAL)
    private val startedAt = System.currentTimeMillis()

    /** True once the user tapped Stop (or WorkManager cancelled this run). */
    private fun stopRequested() = isStopped || prefs.stopRequestedAt >= startedAt

    override suspend fun doWork(): Result = withContext(Dispatchers.IO) {
        if (!prefs.isPaired) return@withContext Result.success()
        inputData.getString(KEY_SHARED)?.let { return@withContext runShared(java.io.File(it)) }
        val instant = inputData.getBoolean(KEY_INSTANT, false)
        // Watch for the next new photo (queued after this run, so it doesn't interrupt it).
        if (instant) armInstant(applicationContext, ExistingWorkPolicy.APPEND_OR_REPLACE)
        if (!running.compareAndSet(false, true)) {
            // Another sync is busy. A new-photo run tries again shortly, so a photo taken
            // after that sync looked at the library isn't left behind.
            return@withContext if (instant) Result.retry() else Result.success()
        }
        try {
            // The cable came and went before this could start.
            if (!Cable.await(applicationContext) && inputData.getBoolean(KEY_CABLE, false)) return@withContext Result.success()
            // "Only on Wi-Fi": a new-photo run may still go over this phone's hotspot (local, no
            // mobile data), but not over mobile data itself.
            if (instant && prefs.wifiOnly && !Cable.isUp && !LocalScan.onUnmeteredNetwork(applicationContext) &&
                LocalScan.hotspotPrefixes(applicationContext).isEmpty()) {
                prefs.lastResult = "New photos wait for Wi-Fi · ${timeNow()}"
                return@withContext Result.success()
            }
            var summary = runSync()
            // Photos taken while this run was busy (a burst, say) don't re-trigger it, so
            // look again until a pass finds nothing new.
            var passes = 1
            while (instant && (lastSent > 0 || burstsWaiting > 0) && passes < 10 && !stopRequested()) {
                if (lastSent == 0) kotlinx.coroutines.delay(BurstFilter.SETTLE_MS) // a burst is still being taken
                summary = runSync()
                passes++
            }
            prefs.lastResult = summary
            WakeWindowScheduler.schedule(applicationContext)
            Result.success()
        } catch (e: kotlinx.coroutines.CancellationException) {
            // Android cancelled the work (e.g. lost network or battery saver): not an error.
            prefs.lastResult = "Sync paused; it continues later · ${timeNow()}"
            throw e
        } catch (e: UnauthorizedException) {
            prefs.lastResult = e.message
            if (instant) Result.success() else Result.failure()
        } catch (e: Exception) {
            prefs.lastResult = "Last sync failed: ${e.message ?: e.javaClass.simpleName}"
            WakeWindowScheduler.schedule(applicationContext)
            // Periodic work just tries again next time; a manual sync gives up. An instant run
            // reports success so the photo watcher queued behind it keeps going.
            if (instant) Result.success() else Result.failure()
        } finally {
            running.set(false)
            // Self-heal: if the photo watcher got lost (e.g. cancelled), any later sync re-arms it.
            if (!instant) armInstant(applicationContext)
        }
    }

    private suspend fun progress(stage: String, done: Int = 0, total: Int = 0) {
        setProgress(workDataOf(KEY_STAGE to stage, KEY_DONE to done, KEY_TOTAL to total))
    }

    private fun battery() = applicationContext.getSystemService(android.os.BatteryManager::class.java)
    /** Sends photos shared to DroidDrop. Retries later if the Mac can't be reached. */
    private suspend fun runShared(manifest: java.io.File): Result {
        if (!manifest.exists()) return Result.success()
        if (!running.compareAndSet(false, true)) return Result.retry() // after the current sync
        try {
            val items = org.json.JSONArray(manifest.readText())
            val remaining = org.json.JSONArray()
            progress("Looking for your Mac…")
            val client = try { connect() } catch (e: UnauthorizedException) {
                prefs.lastResult = e.message; return Result.failure()
            } catch (e: IOException) {
                prefs.lastResult = "Shared photos wait until the Mac can be reached · ${timeNow()}"
                return Result.retry()
            }
            var sent = 0
            try {
                goForeground(0, items.length())
                for (i in 0 until items.length()) {
                    val it = items.getJSONObject(i)
                    val file = java.io.File(it.getString("file"))
                    if (!file.exists()) continue
                    progress("Sending ${it.getString("name")}", i, items.length())
                    try {
                        file.inputStream().use { input ->
                            client.upload(it.getString("key"), it.getString("name"), it.getString("mime"),
                                it.getLong("taken"), file.length(), input) { }
                        }
                        prefs.addSynced(listOf(it.getString("key")))
                        file.delete()
                        sent++
                    } catch (e: IOException) {
                        remaining.put(it)
                    }
                }
            } finally {
                runCatching { client.done() }
            }
            prefs.lastResult = "Sent $sent shared item${if (sent == 1) "" else "s"} · ${timeNow()}"
            if (remaining.length() > 0) { manifest.writeText(remaining.toString()); return Result.retry() }
            manifest.delete()
            return Result.success()
        } finally {
            running.set(false)
        }
    }

    private fun isCharging(): Boolean = battery()?.isCharging == true
    private fun batteryPercent(): Int =
        battery()?.getIntProperty(android.os.BatteryManager.BATTERY_PROPERTY_CAPACITY)?.takeIf { it in 0..100 } ?: 100

    private suspend fun runSync(): String {
        progress("Looking for your Mac…")
        val client = connect()
        try {
            if (inputData.getBoolean(KEY_WAKE_WINDOW, false)) {
                val charging = isCharging()
                if (prefs.macRequirePhoneCharging && !charging) {
                    return "Skipped the Mac's wake-up: phone not charging · ${timeNow()}"
                }
                val min = prefs.macPhoneMinBattery
                if (min > 0 && !charging && batteryPercent() < min) {
                    return "Skipped the Mac's wake-up: battery under $min% · ${timeNow()}"
                }
            }
            runCatching { client.saveSettings(prefs.settingsJson()) }
            return syncWith(client)
        } finally {
            // Lets a Mac that woke up for us go straight back to sleep.
            runCatching { client.done() }
        }
    }

    /** How many items the last pass sent, and burst frames it held back. */
    private var lastSent = 0
    private var burstsWaiting = 0

    private suspend fun syncWith(client: MacClient): String {
        lastSent = 0
        if (stopRequested()) return "Stopped · ${timeNow()}"
        progress("Scanning photo library…")
        val scanner = MediaScanner(applicationContext)
        val items = scanner.scan(prefs.includeVideos, prefs.cameraOnly, prefs.cutoffMs, prefs.burstMode)
        burstsWaiting = scanner.lastBurstsWaiting
        val synced = prefs.loadSynced()
        val candidates = items.filter { it.key !in synced }
        if (candidates.isEmpty()) return "Up to date · ${timeNow()}"

        // Ask the Mac which of these it really needs (it may already have some).
        progress("Comparing with Mac…")
        val needed = ArrayList<MediaItem>()
        val alreadyThere = ArrayList<String>()
        candidates.chunked(500).forEach { batch ->
            val missing = client.missing(batch.map { it.key })
            batch.forEach { if (it.key in missing) needed += it else alreadyThere += it.key }
        }
        prefs.addSynced(alreadyThere)
        if (needed.isEmpty()) return "Up to date · ${timeNow()}"
        if (stopRequested()) return "Stopped · ${timeNow()}"

        goForeground(0, needed.size)
        val canReadLocation = ContextCompat.checkSelfPermission(
            applicationContext, Manifest.permission.ACCESS_MEDIA_LOCATION
        ) == PackageManager.PERMISSION_GRANTED

        var sent = 0
        var failed = 0
        var stopped = false
        for ((i, item) in needed.withIndex()) {
            if (stopRequested()) { stopped = true; break }
            progress("Sending ${item.displayName}", i, needed.size)
            if (i % 5 == 0) goForeground(i, needed.size)
            try {
                try { upload(client, item, canReadLocation) } catch (e: UnauthorizedException) { throw e } catch (e: StoppedException) { throw e } catch (e: IOException) {
                    // The way to the Mac may just have changed, from the cable to Wi-Fi or back: once more over the new one.
                    var back = false
                    for (wait in longArrayOf(0, 1_000, 3_000, 5_000)) {
                        kotlinx.coroutines.delay(wait)
                        if (runCatching { client.ping() }.isSuccess) { back = true; break }
                    }
                    if (!back) throw e
                    upload(client, item, canReadLocation, steady = false)
                }
                prefs.addSynced(listOf(item.key))
                sent++
            } catch (e: UnauthorizedException) {
                throw e
            } catch (e: StoppedException) {
                stopped = true
                break
            } catch (e: IOException) {
                failed++
                // If the Mac went away, stop instead of failing every remaining file.
                if (runCatching { client.ping() }.isFailure) throw IOException("Lost connection to Mac after $sent files")
            }
        }
        lastSent = sent
        progress("Done", needed.size, needed.size)
        return buildString {
            append(if (stopped) "Stopped. Sent $sent of ${needed.size}" else "Sent $sent")
            if (failed > 0) append(", $failed failed (will retry)")
            append(" · ${timeNow()}")
        }
    }

    /** Uses the saved address; if the Mac's IP changed, finds it again by name. */
    private suspend fun connect(): MacClient {
        val token = prefs.token ?: throw UnauthorizedException()
        if (Cable.await(applicationContext)) prefs.macClient(token)?.let { c ->
            runCatching { c.pingInfo() }.getOrNull()?.let { remember(it); return c }
        }
        if (inputData.getBoolean(KEY_CABLE, false)) throw IOException("The cable was unplugged")
        val saved = MacClient(prefs.host!!, prefs.port, token)
        if (!LocalScan.isElsewhere(applicationContext, prefs.host!!)) runCatching { saved.pingInfo() }.getOrNull()?.let {
            remember(it)
            return saved
        }

        val name = prefs.serviceName
        val ctx = applicationContext
        // Bonjour covers the phone's hotspot too (see Discovery); the 30-minute check skips it.
        val found = (if (onDemand || !prefs.hotspotFallback) Discovery(ctx).discover()
                     else Discovery(ctx).discover().filter { LocalScan.hotspotPrefixes(ctx).none { p -> it.host.startsWith(p) } })
            .firstOrNull { name == null || it.serviceName == name || it.serviceName == prefs.macName }
            ?: throw IOException(when {
                LocalScan.onWifi(ctx) -> "Can't reach the Mac on this Wi-Fi. School and office networks often block " +
                    "devices from talking to each other: turn on your phone's hotspot and connect the Mac to it."
                LocalScan.hotspotPrefixes(ctx).isNotEmpty() -> "Mac not found on your hotspot. Is it connected to it, with DroidDrop running?"
                else -> "Mac not found on this network. Is the DroidDrop Mac app running?"
            })
        prefs.host = found.host
        prefs.port = found.port
        return MacClient(found.host, found.port, token).also { remember(it.pingInfo()) }
    }

    private fun remember(info: MacClient.PingInfo) {
        prefs.macWakeIntervalMinutes = info.wakeIntervalMinutes
        prefs.macRequirePhoneCharging = info.requirePhoneCharging
        prefs.macPhoneMinBattery = info.phoneMinBattery
    }

    // Needed for expedited work on Android 11 and older.
    override suspend fun getForegroundInfo(): ForegroundInfo = foregroundInfo(0, 0)

    private fun upload(client: MacClient, item: MediaItem, canReadLocation: Boolean, steady: Boolean = true) {
        val resolver = applicationContext.contentResolver
        // With ACCESS_MEDIA_LOCATION, ask for the untouched original so GPS data survives.
        val uri = if (canReadLocation && Build.VERSION.SDK_INT >= 29) MediaStore.setRequireOriginal(item.uri) else item.uri
        val afd = resolver.openAssetFileDescriptor(uri, "r") ?: throw IOException("Can't open ${item.displayName}")
        afd.use {
            val length = if (it.length != AssetFileDescriptor.UNKNOWN_LENGTH) it.length else item.size
            it.createInputStream().use { input ->
                client.upload(item.key, item.displayName, item.mime, item.dateTakenMs, length, input, ::stopRequested,
                    burstId = item.burstId, steady = steady) { }
            }
        }
    }

    private suspend fun goForeground(done: Int, total: Int) {
        // Android may refuse when the app is in the background; the sync still continues.
        runCatching { setForeground(foregroundInfo(done, total)) }
    }

    private fun foregroundInfo(done: Int, total: Int): ForegroundInfo {
        val nm = applicationContext.getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= 26 && nm.getNotificationChannel(CHANNEL) == null) {
            nm.createNotificationChannel(NotificationChannel(CHANNEL, "Photo sync", NotificationManager.IMPORTANCE_LOW))
        }
        val n = NotificationCompat.Builder(applicationContext, CHANNEL)
            .setSmallIcon(R.drawable.ic_sync)
            .setContentTitle("Syncing photos to ${prefs.macName ?: "Mac"}")
            .setContentText("$done of $total")
            .setProgress(total, done, false)
            .setOngoing(true)
            .setSilent(true)
            .build()
        return if (Build.VERSION.SDK_INT >= 29) {
            ForegroundInfo(NOTIF_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else ForegroundInfo(NOTIF_ID, n)
    }

    private fun timeNow(): String =
        java.text.DateFormat.getTimeInstance(java.text.DateFormat.SHORT).format(java.util.Date())
}
