package com.photosync.android.calendar

import android.Manifest
import android.app.Activity
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.CalendarContract
import android.provider.Settings
import android.util.Log
import androidx.activity.ComponentActivity
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import com.photosync.android.R
import com.photosync.android.link.LinkPrefs
import com.photosync.android.link.LinkService
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors

/** Answers the Mac's questions about this phone's calendars, one after another, and says when something in them changed. */
class CalendarLink(private val context: Context, private val busy: () -> Unit, private val send: (JSONObject, ByteArray) -> Unit) {
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val prefs = LinkPrefs(context)
    private var watching = false
    private val changed = Runnable { if (isOn) send(JSONObject().put("t", "cal-changed"), NOTHING) }
    private val observer = object : ContentObserver(main) {
        // An account that syncs makes many changes in a row.
        override fun onChange(self: Boolean) { main.removeCallbacks(changed); main.postDelayed(changed, 3_000) }
    }

    private val isOn get() = prefs.shareCalendars && isAllowed(context)

    /** Tells the Mac whether it can merge: after connecting, and when the person changed it. */
    fun tell() {
        val on = isOn
        main.post {
            if (on != watching) {
                watching = on
                if (on) context.contentResolver.registerContentObserver(CalendarContract.CONTENT_URI, true, observer)
                else context.contentResolver.unregisterContentObserver(observer)
            }
        }
        if (on) context.getSystemService(NotificationManager::class.java).cancel(NOTIFICATION)
        send(JSONObject().put("t", "cal-state").put("on", on), NOTHING)
    }

    fun close() {
        worker.shutdown()
        main.post { main.removeCallbacks(changed); if (watching) context.contentResolver.unregisterContentObserver(observer); watching = false }
    }

    fun handle(m: JSONObject) {
        if (m.optString("t") == "cal-ask") return if (isOn) tell() else ask()
        runCatching { worker.execute { busy(); answer(m) } }
    }

    private fun answer(m: JSONObject) {
        val header = JSONObject().put("t", "cal-answer").put("id", m.optString("id"))
        try {
            if (!isOn) return send(header.put("error", "Calendars are turned off on the phone").put("lost", true), NOTHING)
            val calendars = PhoneCalendars(context)
            val from = m.optLong("from")
            val to = m.optLong("to")
            val result = when (m.getString("t")) {
                "cal-list" -> calendars.list().toString()
                "cal-read" -> return sendAll(calendars.read(from, to, m.getJSONArray("ids").strings()), header)
                "cal-add" -> calendars.add(m.getJSONObject("event"), m.getString("cal"), from, to).toString()
                "cal-change" -> calendars.change(m.getJSONObject("event"), m.getJSONArray("fields").strings(),
                    m.getJSONArray("without").strings().map(String::toLong), from, to).toString()
                "cal-remove" -> { calendars.remove(m.getJSONObject("event")); "" }
                else -> calendars.make(m.getString("name")).toString()
            }
            send(header, result.toByteArray())
        } catch (e: Exception) {
            Log.w("Calendars", "${m.optString("t")}: $e")
            val lost = e is SecurityException
            send(header.put("error", when {
                lost -> "Android doesn't allow access to the phone's calendars"
                e is CalendarProblem -> e.message
                else -> "The phone couldn't do it: ${e.message}"
            }).put("lost", lost), NOTHING)
        }
    }

    /** One event per line, in pieces that fit in a message. */
    private fun sendAll(events: List<JSONObject>, header: JSONObject) {
        val piece = ByteArrayOutputStream()
        for (e in events) {
            piece.write(e.toString().toByteArray()); piece.write('\n'.code)
            if (piece.size() > PIECE) { send(JSONObject(header.toString()).put("more", true), piece.toByteArray()); piece.reset() }
        }
        send(header, piece.toByteArray())
    }

    private fun JSONArray.strings() = (0 until length()).map { getString(it) }

    /** The Mac wants to merge the calendars, but the person hasn't turned that on here yet. */
    private fun ask() {
        val nm = context.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(CHANNEL, "Questions from your Mac", NotificationManager.IMPORTANCE_HIGH))
        nm.notify(NOTIFICATION, NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.ic_link)
            .setContentTitle("Merge calendars with ${prefs.macName}?")
            .setContentText("Tap to let it read this phone's calendars and add events.")
            .setAutoCancel(true)
            .setContentIntent(PendingIntent.getActivity(context, 3, Intent(context, CalendarAskActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
            .build())
    }

    companion object {
        private const val CHANNEL = "storage" // shared with PhoneStorage's question
        private const val NOTIFICATION = 88
        private const val PIECE = 256 * 1024
        private val NOTHING = ByteArray(0)
        val PERMISSIONS = arrayOf(Manifest.permission.READ_CALENDAR, Manifest.permission.WRITE_CALENDAR)

        fun isAllowed(context: Context) = PERMISSIONS.all { ContextCompat.checkSelfPermission(context, it) == PackageManager.PERMISSION_GRANTED }

        /** After saying no twice, Android doesn't ask any more: only its settings can change it. */
        fun openSettingsIfRefused(context: Context) {
            val activity = context as? Activity ?: return
            if (PERMISSIONS.any { ActivityCompat.shouldShowRequestPermissionRationale(activity, it) }) return
            activity.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${context.packageName}")))
        }
    }
}

/** Android's own question, after a tap on the notification. */
class CalendarAskActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val ask = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
            if (CalendarLink.isAllowed(this)) turnOn() else CalendarLink.openSettingsIfRefused(this)
            finish()
        }
        if (CalendarLink.isAllowed(this)) { turnOn(); finish() } else if (savedInstanceState == null) ask.launch(CalendarLink.PERMISSIONS)
    }

    private fun turnOn() {
        LinkPrefs(this).shareCalendars = true
        LinkService.calendarsChanged()
    }
}
