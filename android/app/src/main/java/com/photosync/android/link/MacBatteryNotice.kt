package com.photosync.android.link

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import androidx.core.app.NotificationCompat
import com.photosync.android.MainActivity
import com.photosync.android.R

/** The notifications about the Mac's battery, as the Mac tells it. */
class MacBatteryNotice(private val context: Context) {
    private val manager = context.getSystemService(NotificationManager::class.java)
    private val prefs = LinkPrefs(context)

    fun heard(percent: Int, charging: Boolean) {
        if (percent !in 0..100) return
        // What no longer applies goes away: plugged in, or taken off the charger.
        manager.cancel(if (charging) LOW else HIGH)
        val (next, alert) = prefs.macBatterySaid.news(percent, charging, prefs.macLowAlert, prefs.macHighAlert)
        prefs.macBatterySaid = next
        when (alert) {
            BatteryAlerts.Alert.LOW -> show(LOW, "${prefs.macName}: battery at $percent%", "Time to plug it in.")
            BatteryAlerts.Alert.HIGH -> show(HIGH,
                if (percent >= 100) "${prefs.macName} is fully charged" else "${prefs.macName} is charged to $percent%",
                "You can unplug it.")
            null -> {}
        }
    }

    fun clear() {
        manager.cancel(LOW)
        manager.cancel(HIGH)
    }

    private fun show(id: Int, title: String, text: String) {
        manager.createNotificationChannel(NotificationChannel(CHANNEL, "Your Mac's battery", NotificationManager.IMPORTANCE_DEFAULT))
        manager.notify(id, NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.ic_link)
            .setContentTitle(title)
            .setContentText(text)
            .setContentIntent(PendingIntent.getActivity(context, id, MainActivity.macTab(context), PendingIntent.FLAG_IMMUTABLE))
            .setAutoCancel(true)
            .build())
    }

    private companion object {
        const val CHANNEL = "mac-battery"
        const val LOW = 41
        const val HIGH = 42
    }
}
