package com.photosync.android.link

import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Bundle
import android.os.IBinder
import android.service.notification.StatusBarNotification
import android.text.format.DateFormat
import android.util.Log
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import com.photosync.android.MainActivity
import com.photosync.android.R
import com.photosync.android.ui.DroidDropTheme
import kotlinx.coroutines.flow.MutableStateFlow
import java.util.Date

/**
 * An alarm of our own, for snoozing a time chosen on the Mac, and for when the clock app stopped without snoozing.
 * Android keeps it, like any alarm clock's, so it rings without the Mac and also when this app isn't running.
 */
object SnoozeAlarm {
    private const val RINGING = "alarm"
    private const val WAITING = "alarm-snoozed"
    private const val RINGING_NOTE = 80
    private const val WAITING_NOTE = 81
    internal const val RING = "com.photosync.android.ALARM_RING"
    internal const val STOP = "com.photosync.android.ALARM_STOP"
    internal const val SNOOZE = "com.photosync.android.ALARM_SNOOZE"
    internal const val CANCEL = "com.photosync.android.ALARM_CANCEL"

    /** The title of the alarm that rings now. */
    val ringing = MutableStateFlow<String?>(null)

    private fun prefs(context: Context) = context.getSharedPreferences("alarm", Context.MODE_PRIVATE)
    private fun manager(context: Context) = context.getSystemService(AlarmManager::class.java)

    /** Without notifications there would be no way to stop it. */
    fun isPossible(context: Context) = NotificationManagerCompat.from(context).areNotificationsEnabled() &&
        (Build.VERSION.SDK_INT < 31 || manager(context).canScheduleExactAlarms())

    fun isRinging(sbn: StatusBarNotification) = sbn.id == RINGING_NOTE

    private fun broadcast(context: Context, action: String) = PendingIntent.getBroadcast(context, 0,
        Intent(context, SnoozeAlarmReceiver::class.java).setAction(action), PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)

    /** What [set] did, for [undo]. */
    class Change(val oldAt: Long, val oldTitle: String, val at: Long, val title: String)

    fun set(context: Context, title: String, minutes: Int): Change {
        var at = System.currentTimeMillis() + minutes * 60_000L
        var name = title
        // Two at once: both ring at the earliest time.
        val before = prefs(context).getLong("at", 0)
        val nameBefore = title(context)
        if (before > 0) {
            at = minOf(at, before)
            if (nameBefore != title) name = "$nameBefore, $title"
        }
        // commit: the process may be gone right after this.
        prefs(context).edit().putString("title", name).putLong("at", at).commit()
        schedule(context, name, at)
        return Change(before, nameBefore, at, name)
    }

    /** Back to how it was before, unless something else changed it since. */
    fun undo(context: Context, change: Change) {
        if (prefs(context).getLong("at", 0) != change.at || title(context) != change.title) return
        if (change.oldAt == 0L) return cancel(context)
        prefs(context).edit().putString("title", change.oldTitle).putLong("at", change.oldAt).commit()
        schedule(context, change.oldTitle, change.oldAt)
    }

    private fun schedule(context: Context, title: String, at: Long) {
        val open = PendingIntent.getActivity(context, 3, Intent(context, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        try {
            manager(context).setAlarmClock(AlarmManager.AlarmClockInfo(at, open), broadcast(context, RING))
        } catch (e: SecurityException) { // Android 12: the person took the permission away; this can be some minutes late
            Log.w("Link", "No exact alarm: $e")
            manager(context).setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, broadcast(context, RING))
        }
        channels(context)
        note(context, WAITING_NOTE, NotificationCompat.Builder(context, WAITING)
            .setSmallIcon(R.drawable.sym_alarm).setContentTitle(title)
            .setContentText("Snoozed until ${DateFormat.getTimeFormat(context).format(Date(at))}")
            .setOngoing(true).setShowWhen(false).setSilent(true).setContentIntent(open)
            .addAction(0, "Dismiss", broadcast(context, CANCEL)).build())
    }

    fun cancel(context: Context) {
        manager(context).cancel(broadcast(context, RING))
        prefs(context).edit().clear().commit()
        NotificationManagerCompat.from(context).cancel(WAITING_NOTE)
    }

    /** After a restart, Android has forgotten it. */
    fun restore(context: Context) {
        val at = prefs(context).getLong("at", 0)
        if (at > 0) schedule(context, title(context), at) // in the past: rings right away
    }

    private fun title(context: Context) = prefs(context).getString("title", null) ?: "Alarm"

    internal fun ring(context: Context) {
        val title = title(context)
        cancel(context)
        ContextCompat.startForegroundService(context, Intent(context, SnoozeAlarmService::class.java).setAction(RING).putExtra("title", title))
    }

    fun stop(context: Context) { context.stopService(Intent(context, SnoozeAlarmService::class.java)) }

    fun snooze(context: Context, minutes: Int) {
        set(context, ringing.value ?: return, minutes)
        stop(context)
    }

    private fun channels(context: Context) = context.getSystemService(NotificationManager::class.java).run {
        createNotificationChannel(NotificationChannel(RINGING, "Snoozed alarms that ring", NotificationManager.IMPORTANCE_HIGH)
            .apply { setSound(null, null); lockscreenVisibility = Notification.VISIBILITY_PUBLIC })
        createNotificationChannel(NotificationChannel(WAITING, "Snoozed alarms", NotificationManager.IMPORTANCE_LOW))
    }

    private fun note(context: Context, id: Int, n: Notification) {
        try { NotificationManagerCompat.from(context).notify(id, n) } catch (e: SecurityException) { Log.w("Link", "No notification: $e") }
    }

    internal fun show(service: Service, title: String) {
        channels(service)
        val screen = PendingIntent.getActivity(service, 4, Intent(service, SnoozeAlarmActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_NO_USER_ACTION), PendingIntent.FLAG_IMMUTABLE)
        val n = NotificationCompat.Builder(service, RINGING)
            .setSmallIcon(R.drawable.sym_alarm).setContentTitle(title).setContentText("Snoozed alarm")
            .setCategory(NotificationCompat.CATEGORY_ALARM).setPriority(NotificationCompat.PRIORITY_MAX)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC).setOngoing(true)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .setContentIntent(screen).setFullScreenIntent(screen, true)
            .addAction(0, "Snooze", broadcast(service, SNOOZE)).addAction(0, "Dismiss", broadcast(service, STOP)).build()
        val sound = if (Build.VERSION.SDK_INT >= 29) ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK else 0
        if (Build.VERSION.SDK_INT < 34) return ServiceCompat.startForeground(service, RINGING_NOTE, n, sound)
        try { // what Android has for alarms
            ServiceCompat.startForeground(service, RINGING_NOTE, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SYSTEM_EXEMPTED)
        } catch (e: Exception) {
            Log.w("Link", "Not as an alarm: $e")
            ServiceCompat.startForeground(service, RINGING_NOTE, n, sound)
        }
    }

    /** Nobody was there. */
    internal fun missed(context: Context, title: String) = note(context, WAITING_NOTE, NotificationCompat.Builder(context, WAITING)
        .setSmallIcon(R.drawable.sym_alarm).setContentTitle("Missed alarm").setContentText(title).setAutoCancel(true).build())
}

class SnoozeAlarmReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            SnoozeAlarm.RING -> SnoozeAlarm.ring(context)
            SnoozeAlarm.STOP -> SnoozeAlarm.stop(context)
            SnoozeAlarm.SNOOZE -> SnoozeAlarm.snooze(context, 5)
            SnoozeAlarm.CANCEL -> SnoozeAlarm.cancel(context)
        }
    }
}

/** Rings until someone stops it, for ten minutes at most. */
class SnoozeAlarmService : Service() {
    private var title = "Alarm"
    private val ringer by lazy {
        Ringer(this, loud = false, seconds = 600) { on -> if (!on && SnoozeAlarm.ringing.value != null) { SnoozeAlarm.missed(this, title); stopSelf() } }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        title = intent?.getStringExtra("title") ?: title
        // Even if Android refuses the notification, it should make itself heard.
        runCatching { SnoozeAlarm.show(this, title) }.onFailure { Log.w("Link", "Couldn't show the alarm: $it") }
        SnoozeAlarm.ringing.value = title
        ringer.start()
        return START_REDELIVER_INTENT
    }

    override fun onDestroy() {
        SnoozeAlarm.ringing.value = null
        ringer.stop()
        super.onDestroy()
    }
}

/** Fills the screen when the phone is locked. */
class SnoozeAlarmActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= 27) { setShowWhenLocked(true); setTurnScreenOn(true) }
        else @Suppress("DEPRECATION") window.addFlags(WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        enableEdgeToEdge()
        setContent {
            val title by SnoozeAlarm.ringing.collectAsState()
            LaunchedEffect(title) { if (title == null) finish() } // stopped, here or on the Mac
            DroidDropTheme {
                Surface(Modifier.fillMaxSize()) {
                    Column(Modifier.safeDrawingPadding().padding(32.dp), Arrangement.SpaceEvenly, Alignment.CenterHorizontally) {
                        Icon(painterResource(R.drawable.sym_alarm), null, Modifier.size(96.dp))
                        Text(title.orEmpty(), style = MaterialTheme.typography.displaySmall, textAlign = TextAlign.Center)
                        Column(Modifier.fillMaxWidth(), Arrangement.spacedBy(12.dp)) {
                            Button({ SnoozeAlarm.stop(this@SnoozeAlarmActivity) }, Modifier.fillMaxWidth().height(64.dp)) { Text("Dismiss") }
                            OutlinedButton({ SnoozeAlarm.snooze(this@SnoozeAlarmActivity, 5) }, Modifier.fillMaxWidth().height(64.dp)) { Text("Snooze 5 minutes") }
                        }
                    }
                }
            }
        }
    }
}
