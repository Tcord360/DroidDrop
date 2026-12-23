package clock

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper

/**
 * Rings like Samsung's Clock does, as far as other apps can tell: a notification without buttons, and a message that
 * stops it. "deaf" makes it ignore that message, "nosnooze" is an alarm that has snoozing turned off,
 * and "late" is after how many milliseconds it shows that it snoozed.
 */
class AlarmService : Service() {
    private lateinit var alarm: Intent
    private val manager by lazy { getSystemService(NotificationManager::class.java) }
    private val stop = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (alarm.getBooleanExtra("deaf", false)) return
            val dismiss = intent.getBooleanExtra("bDismiss", false)
            if (!dismiss && !alarm.getBooleanExtra("nosnooze", false)) {
                val snoozed = note("notification_channel_snoozed_alarm", "Snoozed")
                Handler(Looper.getMainLooper()).postDelayed({ manager.notify(2, snoozed) }, alarm.getIntExtra("late", 0).toLong())
            }
            stopSelf()
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        val filter = IntentFilter("com.samsung.sec.android.clockpackage.alarm.ALARM_STOP")
        if (Build.VERSION.SDK_INT >= 33) registerReceiver(stop, filter, RECEIVER_EXPORTED) else registerReceiver(stop, filter)
    }

    override fun onStartCommand(intent: Intent, flags: Int, startId: Int): Int {
        if (intent.action == "stop") { stopSelf(); return START_NOT_STICKY } // stopped on the phone
        if (intent.action == "missed") {
            val title = intent.getStringExtra("title")!!
            manager.createNotificationChannel(NotificationChannel("notification_channel_missed_alarm", "Missed", NotificationManager.IMPORTANCE_DEFAULT))
            startForeground(3, note("starting", "Starting")) // what Android wants from a service
            manager.notify(title.hashCode(), Notification.Builder(this, "notification_channel_missed_alarm")
                .setSmallIcon(android.R.drawable.ic_lock_idle_alarm).setContentTitle("Missed").setContentText("9:45 PM, $title").build())
            stopSelf()
            return START_NOT_STICKY
        }
        if (intent.action == "snooze") {
            manager.notify(2, note("notification_channel_snoozed_alarm", "Snoozed"))
            stopSelf()
            return START_NOT_STICKY
        }
        alarm = intent
        manager.cancel(2)
        startForeground(1, note("notification_channel_firing_alarm_and_timer_in_dex", intent.getStringExtra("title")!!))
        return START_NOT_STICKY
    }

    override fun onDestroy() { unregisterReceiver(stop); AlarmActivity.shown?.finish() }

    private fun note(channel: String, title: String): Notification {
        manager.createNotificationChannel(NotificationChannel(channel, channel, NotificationManager.IMPORTANCE_HIGH))
        return Notification.Builder(this, channel).setSmallIcon(android.R.drawable.ic_lock_idle_alarm).setCategory(Notification.CATEGORY_ALARM)
            .setContentTitle(title).setContentText("Alarm").setWhen(System.currentTimeMillis()).setOngoing(true).build()
    }
}
