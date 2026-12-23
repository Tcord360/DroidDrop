package com.photosync.android.link

import android.app.ActivityOptions
import android.app.Notification
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.service.notification.StatusBarNotification
import android.util.Log
import org.json.JSONObject

/** What a clock app's notification is about. Kept free of Android calls so it can be tested. */
enum class AlarmNote {
    RINGING, SNOOZED, OTHER;

    companion object {
        const val SAMSUNG = "com.sec.android.app.clockpackage"
        private val desk = setOf("com.google.android.deskclock", "com.android.deskclock")
        private const val PINNED = Notification.FLAG_ONGOING_EVENT or Notification.FLAG_NO_CLEAR or Notification.FLAG_FOREGROUND_SERVICE

        /** Clock apps that are known to show a notification while an alarm is snoozed. */
        fun showsSnoozed(pkg: String) = pkg == SAMSUNG || pkg in desk

        fun of(pkg: String, category: String?, flags: Int, channel: String?, fullScreen: Boolean): AlarmNote {
            val pinned = flags and PINNED != 0
            val alarm = category == Notification.CATEGORY_ALARM
            return when {
                // Samsung's snoozed alarm has the alarm category too, and its timer shares the ringing alarm's channel.
                pkg == SAMSUNG -> when {
                    !pinned || !alarm -> OTHER
                    channel.orEmpty().startsWith("notification_channel_firing_alarm") -> RINGING
                    channel.orEmpty().contains("snoozed") -> SNOOZED
                    else -> OTHER
                }
                // A running timer has the alarm category as well, but doesn't fill the screen.
                pinned && alarm && fullScreen -> RINGING
                pkg in desk && !alarm -> SNOOZED // or an alarm that's coming up; only looked at right after snoozing one
                else -> OTHER
            }
        }
    }
}

/** Which of a notification's buttons does what. Clock apps only give them a name, in the phone's language. */
object AlarmButtons {
    private val snooze = listOf("snooze", "sluimer", "schlummer", "später", "rappel", "répéter", "posponer", "aplazar", "repetir",
        "posticipa", "ritarda", "soneca", "adiar", "suspender")
    private val stop = listOf("dismiss", "stop", "turn off", "sluit", "beëindig", "uitzetten", "uitschakelen", "verwijder", "beenden",
        "schließen", "ausschalten", "arrêter", "ignorer", "fermer", "descartar", "detener", "cerrar", "ignora", "interrompi",
        "chiudi", "dispensar", "parar", "encerrar")

    /** True for a button that dismisses, false for one that snoozes, null for anything else. */
    fun kind(name: String): Boolean? = name.lowercase().let { n ->
        if (snooze.any { it in n }) false else if (stop.any { it in n }) true else null
    }

    /** The button's place, or null when it can't be told. */
    fun find(names: List<String>, dismiss: Boolean): Int? {
        fun place(words: List<String>) = names.indexOfFirst { n -> words.any { it in n.lowercase() } }.takeIf { it >= 0 }
        val snoozeAt = place(snooze)
        val stopAt = names.indices.firstOrNull { i -> i != snoozeAt && stop.any { it in names[i].lowercase() } }
        (if (dismiss) stopAt else snoozeAt)?.let { return it }
        // Two buttons and one is the other thing.
        val other = if (dismiss) snoozeAt else stopAt
        return if (names.size == 2 && other != null) 1 - other else null
    }
}

/** Which thing on the clock's screen is the button. Kept free of Android calls so it can be tested. */
object AlarmScreen {
    class Thing(val id: String, val label: String, val clickable: Boolean)

    fun isButtonWord(label: String) = label.length <= 24 && AlarmButtons.kind(label) != null

    fun find(things: List<Thing>, title: String, dismiss: Boolean): Int? {
        fun best(which: (Thing) -> Boolean) = things.indices.filter { which(things[it]) }.let { all -> all.firstOrNull { things[it].clickable } ?: all.firstOrNull() }
        // An alarm can be named "Stop working", so never its title.
        return best { it.label != title && it.label.length <= 24 && AlarmButtons.kind(it.label) == dismiss }
            ?: best { it.label != title && AlarmButtons.kind(it.id.replace('_', ' ')) == dismiss }
    }
}

/**
 * Alarms that ring on this phone, for the Mac. The phone's own clock app keeps doing the ringing: this only watches
 * its notification and passes on what the person chose on the Mac. Without the Mac, nothing here changes an alarm.
 */
object Alarms {
    private const val TAG = "Link"
    private const val SNOOZE_MINUTES = 5

    private class Ringing(val id: String, val pkg: String, val title: String, val time: Long, var note: Notification)

    private val main = Handler(Looper.getMainLooper())
    /** By notification key. A clock app can have two for one alarm; those share an id. */
    private val live = LinkedHashMap<String, Ringing>()
    /** When each clock app last showed a snoozed alarm, on a clock that doesn't jump when the time is set. */
    private val snoozedAt = HashMap<String, Long>()
    /** What was set here because the clock app didn't seem to snooze, for as long as it may still turn out that it did. */
    private var backup: Backup? = null
    private class Backup(val pkg: String, val before: Set<String>, val alarm: SnoozeAlarm.Change)
    private val busy = HashSet<String>()
    /** Alarms that were dismissed or snoozed on the Mac, by title, and when. */
    private val answered = HashMap<String, Long>()

    /** True for an alarm that rings; that never goes to the Mac as an ordinary notification. */
    fun posted(context: Context, sbn: StatusBarNotification): Boolean {
        val n = sbn.notification
        val kind = if (sbn.packageName != context.packageName) kindOf(sbn)
        else if (SnoozeAlarm.isRinging(sbn)) AlarmNote.RINGING else AlarmNote.OTHER
        if (kind == AlarmNote.SNOOZED) {
            synchronized(live) { snoozedAt[sbn.packageName] = SystemClock.elapsedRealtime() }
            Log.i(TAG, "A snoozed alarm shows (${sbn.packageName})")
            main.post { dropBackup(context, sbn.packageName, setOf(sbn.key)) }
        }
        if (kind != AlarmNote.RINGING) { removed(sbn.key); return false }
        val title = n.extras.getCharSequence(Notification.EXTRA_TITLE)?.toString()?.trim().orEmpty().ifEmpty { "Alarm" }.take(200)
        val time = n.`when`.takeIf { it > 0 } ?: 0
        val id = "${sbn.packageName}|$title|${time / 60_000}"
        val alarm = Ringing(id, sbn.packageName, title, time.takeIf { it > 0 } ?: sbn.postTime, n)
        val (isNew, gone) = synchronized(live) {
            val known = live.values.any { it.id == id }
            val before = live.put(sbn.key, alarm)
            !known to before?.id?.takeIf { old -> live.values.none { it.id == old } }
        }
        gone?.let { say("alarm-gone", it) }
        if (isNew) {
            Log.i(TAG, "An alarm rings (${sbn.packageName})")
            synchronized(live) { answered.remove(title) }
            if (sbn.packageName != context.packageName) LinkPrefs(context).clock = sbn.packageName
            tell(context, alarm)
        }
        return true
    }

    private fun kindOf(sbn: StatusBarNotification) = sbn.notification.let {
        AlarmNote.of(sbn.packageName, it.category, it.flags, it.channelId, it.fullScreenIntent != null)
    }

    /** The snoozed alarms a clock app shows right now, by notification key. */
    private fun snoozed(pkg: String): Set<String> =
        PhoneNotifications.active().filter { it.packageName == pkg && kindOf(it) == AlarmNote.SNOOZED }.map { it.key }.toSet()

    /**
     * The clock app did snooze, only later than expected: then it shouldn't ring twice. Only for Samsung's, which says
     * for sure that an alarm is snoozed, and only for one that wasn't there before. When in doubt, ringing twice is
     * better than not at all.
     */
    private fun dropBackup(context: Context, pkg: String, shown: Set<String>) {
        val b = backup ?: return
        if (pkg != AlarmNote.SAMSUNG || b.pkg != pkg || shown.all { it in b.before }) return
        Log.i(TAG, "The clock app ($pkg) snoozed after all")
        backup = null
        SnoozeAlarm.undo(context, b.alarm)
    }

    /** "Missed alarm", for one that was answered on the Mac: that's not worth telling there. */
    fun isAnswered(context: Context, sbn: StatusBarNotification): Boolean {
        if (sbn.packageName != LinkPrefs(context).clock) return false
        val e = sbn.notification.extras
        val text = "${e.getCharSequence(Notification.EXTRA_TITLE)} ${e.getCharSequence(Notification.EXTRA_TEXT)} ${e.getCharSequence(Notification.EXTRA_BIG_TEXT)}"
        val since = SystemClock.elapsedRealtime() - 60 * 60_000
        return synchronized(live) { answered.any { (title, at) -> at > since && text.contains(title, ignoreCase = true) } }
    }

    fun removed(key: String) {
        val gone = synchronized(live) { live.remove(key)?.takeIf { old -> live.values.none { it.id == old.id } } } ?: return
        say("alarm-gone", gone.id)
    }

    /** Android stopped telling us about notifications: we can't know when it ends. */
    fun lost() = synchronized(live) { live.values.map { it.id }.distinct().also { live.clear() } }.forEach { say("alarm-gone", it) }

    /** The Mac is back, or the person turned this on or off. */
    fun tellAll(context: Context) {
        val all = synchronized(live) { live.values.distinctBy { it.id } }
        if (LinkPrefs(context).sendAlarms) all.forEach { tell(context, it) } else all.forEach { say("alarm-gone", it.id) }
    }

    private fun tell(context: Context, a: Ringing) {
        if (!LinkPrefs(context).sendAlarms) return
        val pkg = if (a.pkg == context.packageName) LinkPrefs(context).clock ?: a.pkg else a.pkg
        val app = runCatching { context.packageManager.run { getApplicationLabel(getApplicationInfo(pkg, 0)).toString() } }.getOrNull()
        LinkService.send(JSONObject().put("t", "alarm").put("id", a.id).put("title", a.title).put("time", a.time).put("pkg", pkg).putOpt("app", app))
    }

    private fun say(type: String, id: String) = LinkService.send(JSONObject().put("t", type).put("id", id))

    private fun find(id: String) = synchronized(live) { live.values.lastOrNull { it.id == id } }

    /**
     * Chosen on the Mac. [minutes] is how long to snooze, or 0 for what the clock app itself does. A time of our own
     * means our own alarm, which is set before the clock's is stopped. Main thread only.
     */
    fun act(context: Context, id: String, snooze: Boolean, minutes: Int) {
        val alarm = find(id) ?: return say("alarm-gone", id)
        if (!busy.add(id)) return
        synchronized(live) { answered[alarm.title] = SystemClock.elapsedRealtime() }
        // Samsung's clock: its buttons on the screen, when the person allowed that.
        val onScreen = alarm.pkg == AlarmNote.SAMSUNG && AlarmButtons.find(names(alarm), dismiss = true) == null && AlarmPresser.isReady
        val wait = if (onScreen) AlarmPresser.MILLIS + 3_500 else 3_500
        main.postDelayed({ busy.remove(id) }, wait + 500)
        if (alarm.pkg == context.packageName) {
            if (snooze) SnoozeAlarm.snooze(context, minutes.takeIf { it > 0 } ?: SNOOZE_MINUTES) else SnoozeAlarm.stop(context)
            return
        }
        val own = snooze && minutes > 0 && SnoozeAlarm.isPossible(context)
        if (own) SnoozeAlarm.set(context, alarm.title, minutes)
        val pressed = SystemClock.elapsedRealtime()
        val before = snoozed(alarm.pkg)
        press(context, alarm, dismiss = !snooze || own)
        if (onScreen) main.postDelayed({
            AlarmPresser.press(alarm.pkg, alarm.title, dismiss = !snooze || own, open = { show(alarm) }) { find(id) != null }
        }, 500)
        main.postDelayed({
            if (find(id) != null) {
                // Someone has to stop it on the phone. If a snooze was asked for, that stays set.
                Log.w(TAG, "The clock app (${alarm.pkg}) didn't react")
                val access = alarm.pkg == AlarmNote.SAMSUNG && !AlarmPresser.isOn(context)
                if (access) AlarmPresser.ask(context)
                LinkService.send(JSONObject().put("t", "alarm-stuck").put("id", id).put("access", access).put("details", describe(context, alarm)))
            } else if (snooze && !own && AlarmNote.showsSnoozed(alarm.pkg) &&
                synchronized(live) { (snoozedAt[alarm.pkg] ?: 0) < pressed } && (snoozed(alarm.pkg) - before).isEmpty()) {
                // Stopped, but not snoozed: snoozing can be off for this alarm. Nobody should oversleep because of that.
                Log.w(TAG, "The clock app (${alarm.pkg}) didn't snooze; doing that here")
                val mine = Backup(alarm.pkg, before, SnoozeAlarm.set(context, alarm.title, SNOOZE_MINUTES))
                backup = mine
                main.postDelayed({ dropBackup(context, alarm.pkg, snoozed(alarm.pkg)) }, 10_000)
                main.postDelayed({ if (backup === mine) backup = null }, 60_000)
            }
        }, wait)
    }

    private fun names(alarm: Ringing) = alarm.note.actions.orEmpty().map { it.title?.toString().orEmpty() }

    /** Shows the alarm, as a tap on its notification does. Android allows that to an app with an accessibility service. */
    private fun show(alarm: Ringing) {
        val tap = alarm.note.contentIntent ?: alarm.note.fullScreenIntent ?: return
        runCatching {
            if (Build.VERSION.SDK_INT >= 34) tap.send(ActivityOptions.makeBasic()
                .setPendingIntentBackgroundActivityStartMode(ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED).toBundle())
            else tap.send()
        }.onFailure { Log.w(TAG, "Couldn't show the alarm: $it") }
    }

    /** What there is to know about a clock that doesn't react. Never what an alarm is called. */
    private fun describe(context: Context, alarm: Ringing): String {
        val version = runCatching { context.packageManager.getPackageInfo(alarm.pkg, 0).versionName }.getOrNull()
        val n = alarm.note
        return ("${alarm.pkg} $version, ${Build.MODEL}, Android ${Build.VERSION.RELEASE}\n" +
            "channel ${n.channelId}, category ${n.category}, flags ${n.flags}, full screen ${n.fullScreenIntent != null}, " +
            "opens ${n.contentIntent != null}, buttons ${names(alarm)}\n${AlarmPresser.describe(alarm.pkg, alarm.title)}").take(6000)
    }

    private fun press(context: Context, alarm: Ringing, dismiss: Boolean) {
        val buttons = alarm.note.actions.orEmpty()
        val button = AlarmButtons.find(buttons.map { it.title?.toString().orEmpty() }, dismiss)?.let { buttons[it] }
        runCatching {
            when {
                button != null -> button.actionIntent.send()
                // Samsung's clock only has buttons while the phone is on an external screen. Samsung's own Flow and
                // watch apps stop its alarms with this message.
                alarm.pkg == AlarmNote.SAMSUNG -> {
                    context.sendBroadcast(Intent("com.samsung.sec.android.clockpackage.alarm.ALARM_STOP").setPackage(alarm.pkg).putExtra("bDismiss", dismiss))
                    // The same for a timer.
                    if (dismiss) context.sendBroadcast(Intent("com.samsung.sec.android.clockpackage.timer.ACTION_TIMER_ALERT_STOP").setPackage(alarm.pkg))
                }
                else -> Log.w(TAG, "No button for that in ${alarm.pkg}: ${buttons.map { it.title }}")
            }
        }.onFailure { Log.w(TAG, "Couldn't reach the clock app: $it") }
    }
}
