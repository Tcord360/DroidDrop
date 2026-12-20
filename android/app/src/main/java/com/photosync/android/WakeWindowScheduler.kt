package com.photosync.android

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * When the Mac's "receive while asleep" is on, it wakes on a fixed clock grid
 * (every N minutes, counted from midnight UTC, e.g. on the hour). The phone
 * works out the same times and syncs shortly after each one, while the Mac is awake.
 */
object WakeWindowScheduler {
    /** Give the Mac time to wake and rejoin Wi-Fi before the phone knocks. */
    private const val DELAY_AFTER_WAKE_MS = 40_000L

    fun nextSyncTime(nowMs: Long, intervalMinutes: Int): Long {
        val step = intervalMinutes * 60_000L
        var t = (nowMs / step) * step + DELAY_AFTER_WAKE_MS
        if (t <= nowMs + 5_000) t += step
        return t
    }

    fun schedule(context: Context) {
        val prefs = Prefs(context)
        val alarms = context.getSystemService(AlarmManager::class.java)
        val pi = PendingIntent.getBroadcast(
            context, 0, Intent(context, WakeWindowReceiver::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val interval = prefs.macWakeIntervalMinutes
        if (!prefs.isPaired || !prefs.autoSync || interval <= 0) {
            alarms.cancel(pi)
            return
        }
        // Inexact but allowed during Doze, and needs no special permission.
        alarms.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, nextSyncTime(System.currentTimeMillis(), interval), pi)
    }
}

class WakeWindowReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        SyncWorker.syncNow(context, expedited = true, wakeWindow = true)
        WakeWindowScheduler.schedule(context)
    }
}
