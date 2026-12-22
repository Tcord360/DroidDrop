package com.photosync.android.calendar

import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.net.Uri
import android.provider.CalendarContract
import android.provider.CalendarContract.Attendees
import android.provider.CalendarContract.Calendars
import android.provider.CalendarContract.Events
import android.provider.CalendarContract.Instances
import android.provider.CalendarContract.Reminders
import androidx.core.content.contentValuesOf
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.time.Instant
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.util.TimeZone

/** What's wrong, in words for the person. */
class CalendarProblem(message: String) : IOException(message)

/**
 * The calendars on this phone, whatever accounts they're from. The Mac decides what to do with them
 * (CalendarPlan.swift); this only reads and writes. An event looks like CalEvent there.
 *
 * An event with other people in it is never changed or deleted, because its account could mail them.
 */
class PhoneCalendars(context: Context) {
    private val resolver = context.contentResolver

    private fun <T> query(uri: Uri, columns: Array<String>, where: String? = null, args: Array<String>? = null, row: (Cursor) -> T): List<T> {
        val c = resolver.query(uri, columns, where, args, null) ?: throw CalendarProblem("The phone's calendars don't answer")
        return c.use { buildList { while (it.moveToNext()) add(row(it)) } }
    }

    fun list(): JSONArray = JSONArray(query(Calendars.CONTENT_URI, arrayOf(Calendars._ID, Calendars.CALENDAR_DISPLAY_NAME, Calendars.ACCOUNT_NAME,
        Calendars.ACCOUNT_TYPE, Calendars.OWNER_ACCOUNT, Calendars.CALENDAR_COLOR, Calendars.CALENDAR_ACCESS_LEVEL)) {
        val level = it.getInt(6)
        val account = it.getString(2).orEmpty()
        val local = it.getString(3) == CalendarContract.ACCOUNT_TYPE_LOCAL
        JSONObject().put("id", it.getString(0)).put("name", it.getString(1).orEmpty()).put("account", if (local) "On this phone" else account)
            .put("color", String.format("#%06X", it.getInt(5) and 0xFFFFFF)).put("writable", level >= Calendars.CAL_ACCESS_CONTRIBUTOR)
            .put("own", level >= Calendars.CAL_ACCESS_OWNER).put("local", local)
    })

    /** Everything that takes place between [from] and [to], and the events in [ids] whenever they are. */
    fun read(from: Long, to: Long, ids: Collection<String> = emptyList()): List<JSONObject> {
        val times = HashMap<Long, MutableList<Long>>()
        instances(from, to).forEach { (id, begin) -> times.getOrPut(id) { ArrayList() } += begin }
        val wanted = times.keys + ids.mapNotNull(::own)
        return wanted.chunked(400).flatMap { part -> events("${Events._ID} IN (${part.joinToString(",")})", times) }
    }

    private fun instances(from: Long, to: Long, event: Long? = null): List<Pair<Long, Long>> {
        val uri = Instances.CONTENT_URI.buildUpon().also { ContentUris.appendId(it, from); ContentUris.appendId(it, to - 1) }.build()
        return query(uri, arrayOf(Instances.EVENT_ID, Instances.BEGIN), event?.let { "${Instances.EVENT_ID}=$it" }) { it.getLong(0) to it.getLong(1) }
            .filter { it.second >= from || event == null }
    }

    /** The event's own number: one time of a repeating event that was changed is "series/event". */
    private fun own(id: String): Long? = id.substringAfterLast('/').toLongOrNull()

    private fun events(where: String, times: Map<Long, List<Long>>): List<JSONObject> {
        val columns = arrayOf(Events._ID, Events._SYNC_ID, Events.UID_2445, Events.CALENDAR_ID, Events.TITLE, Events.EVENT_LOCATION, Events.DESCRIPTION,
            Events.ALL_DAY, Events.DTSTART, Events.DTEND, Events.DURATION, Events.EVENT_TIMEZONE, Events.RRULE, Events.RDATE, Events.EXRULE,
            Events.ORIGINAL_ID, Events.STATUS, Events.SELF_ATTENDEE_STATUS, Events.ACCOUNT_TYPE)
        val list = query(Events.CONTENT_URI, columns, "($where) AND ${Events.DELETED}=0") { c ->
            fun text(column: String) = c.getString(c.getColumnIndexOrThrow(column)).orEmpty()
            fun number(column: String) = c.getColumnIndexOrThrow(column).let { if (c.isNull(it)) null else c.getLong(it) }
            val id = c.getLong(0)
            val start = number(Events.DTSTART) ?: 0
            val series = number(Events.ORIGINAL_ID)
            val allDay = number(Events.ALL_DAY) == 1L
            val repeats = series == null && (text(Events.RRULE).isNotEmpty() || text(Events.RDATE).isNotEmpty())
            var end = number(Events.DTEND) ?: (start + duration(text(Events.DURATION)))
            if (allDay && end <= start) end = start + DAY
            val rule = when {
                !repeats -> ""
                // More than one rule, or separate extra dates: the Mac can't have that.
                text(Events.RDATE).isNotEmpty() || text(Events.EXRULE).isNotEmpty() || text(Events.RRULE).trim().contains('\n') -> "?"
                else -> text(Events.RRULE)
            }
            val sync = text(Events._SYNC_ID)
            val uid = if (series != null) "" else text(Events.UID_2445).ifEmpty { if (sync.isNotEmpty() && text(Events.ACCOUNT_TYPE) == "com.google") "$sync@google.com" else "" }
            id to JSONObject().put("id", if (series == null) "$id" else "$series/$id").put("uid", uid).put("cal", text(Events.CALENDAR_ID))
                .put("title", text(Events.TITLE)).put("place", text(Events.EVENT_LOCATION)).put("notes", text(Events.DESCRIPTION))
                .put("allDay", allDay).put("start", start).put("end", end)
                .put("zone", if (allDay) "UTC" else text(Events.EVENT_TIMEZONE).ifEmpty { TimeZone.getDefault().id })
                .put("rule", rule)
                .put("off", number(Events.STATUS) == Events.STATUS_CANCELED.toLong() || number(Events.SELF_ATTENDEE_STATUS) == Attendees.ATTENDEE_STATUS_DECLINED.toLong())
                .apply { if (repeats) put("dates", JSONArray(times[id].orEmpty().sorted())) }
        }.toMap()
        if (list.isEmpty()) return emptyList()

        val ids = list.keys.joinToString(",")
        // Times that were changed on their own. A cancelled one is just gone.
        query(Events.CONTENT_URI, arrayOf(Events.ORIGINAL_ID, Events.ORIGINAL_INSTANCE_TIME, Events.STATUS),
            "${Events.ORIGINAL_ID} IN ($ids) AND ${Events.DELETED}=0") { Triple(it.getLong(0), it.getLong(1), if (it.isNull(2)) -1 else it.getInt(2)) }
            .filter { it.third != Events.STATUS_CANCELED }.groupBy({ it.first }, { it.second })
            .forEach { (id, moved) -> list[id]?.put("moved", JSONArray(moved.sorted())) }
        val people = invited(ids)
        list.forEach { (id, e) -> if (id in people) e.put("people", true) }
        query(Reminders.CONTENT_URI, arrayOf(Reminders.EVENT_ID, Reminders.MINUTES, Reminders.METHOD), "${Reminders.EVENT_ID} IN ($ids)") {
            Triple(it.getLong(0), it.getInt(1), it.getInt(2))
        }.filter { it.second >= 0 && it.third != Reminders.METHOD_EMAIL && it.third != Reminders.METHOD_SMS }.groupBy({ it.first }, { it.second })
            .forEach { (id, minutes) -> list[id]?.put("alerts", JSONArray(minutes.distinct().sorted())) }
        return list.values.toList()
    }

    /** Which of these events have someone else in them. */
    private fun invited(ids: String): Set<Long> {
        val own = HashMap<Long, List<String>>()
        // Someone else's event, even when the guest list is hidden.
        val theirs = query(Events.CONTENT_URI, arrayOf(Events._ID, Events.ORGANIZER, Events.OWNER_ACCOUNT, Events.ACCOUNT_NAME, Events.ACCOUNT_TYPE), "${Events._ID} IN ($ids)") {
            val by = it.getString(1).orEmpty().lowercase()
            val me = listOf(it.getString(2).orEmpty().lowercase(), it.getString(3).orEmpty().lowercase())
            own[it.getLong(0)] = me
            it.getLong(0) to (by.isNotEmpty() && by !in me && it.getString(4) != CalendarContract.ACCOUNT_TYPE_LOCAL)
        }.filter { it.second }.map { it.first }
        val others = query(Attendees.CONTENT_URI, arrayOf(Attendees.EVENT_ID, Attendees.ATTENDEE_EMAIL), "${Attendees.EVENT_ID} IN ($ids)") {
            it.getLong(0) to it.getString(1).orEmpty().lowercase()
        }.filter { (id, who) -> who !in own[id].orEmpty() }.map { it.first }
        return (others + theirs).toSet()
    }

    /** Adds a copy, without people. When it repeats, only at the times in "dates". */
    fun add(event: JSONObject, calendar: String, from: Long, to: Long): JSONObject {
        val values = values(event, ALL).apply { put(Events.CALENDAR_ID, calendar.toLong()) }
        val alerts = event.optJSONArray("alerts")?.let { a -> (0 until a.length()).map(a::getInt) }.orEmpty()
        val id = ContentUris.parseId(resolver.insert(Events.CONTENT_URI, values) ?: throw CalendarProblem("The phone didn't save it"))
        for (minutes in alerts) resolver.insert(Reminders.CONTENT_URI, contentValuesOf(Reminders.EVENT_ID to id,
            Reminders.MINUTES to minutes, Reminders.METHOD to Reminders.METHOD_ALERT))
        val dates = event.optJSONArray("dates") ?: JSONArray()
        if (event.optString("rule").isNotEmpty() && dates.length() > 0) {
            val wanted = (0 until dates.length()).map(dates::getLong).toSet()
            // Not at the very edges: which days still count there depends on the time zone.
            takeOut(id, instances(from + 2 * DAY, to - 2 * DAY, id).map { it.second }.filter { it !in wanted })
        }
        return one(id, from, to)
    }

    /** Changes [fields], and takes the event out at the times in [without], which were moved and are events by themselves. */
    fun change(event: JSONObject, fields: List<String>, without: List<Long>, from: Long, to: Long): JSONObject {
        val id = own(event.getString("id")) ?: throw CalendarProblem("The event is gone")
        if (one(id, from, to).optBoolean("people")) throw CalendarProblem("Other people are in this event")
        if (fields.isNotEmpty() && resolver.update(ContentUris.withAppendedId(Events.CONTENT_URI, id), values(event, fields), null, null) != 1)
            throw CalendarProblem("The phone didn't save it")
        takeOut(id, without)
        return one(id, from, to)
    }

    /** Deletes a duplicate the person pointed at, if it still is what they saw. */
    fun remove(event: JSONObject) {
        val id = own(event.getString("id")) ?: throw CalendarProblem("The event is gone")
        val now = one(id, 0, 1)
        if (now.optBoolean("people")) throw CalendarProblem("Other people are in this event")
        if (listOf("title", "start", "end", "cal", "allDay").any { now.get(it).toString() != event.get(it).toString() })
            throw CalendarProblem("This changed in the meantime, so nothing was deleted.")
        if (resolver.delete(ContentUris.withAppendedId(Events.CONTENT_URI, id), null, null) != 1) throw CalendarProblem("The phone didn't delete it")
    }

    /** A calendar that's only on this phone. Apps can't add one to a Google account. */
    fun make(name: String): JSONObject {
        fun find() = list().let { l -> (0 until l.length()).map(l::getJSONObject) }.firstOrNull { it.getString("name") == name && it.getBoolean("local") }
        find()?.let { return it } // made before, but the answer got lost
        val account = "DroidDrop"
        val uri = Calendars.CONTENT_URI.buildUpon().appendQueryParameter(CalendarContract.CALLER_IS_SYNCADAPTER, "true")
            .appendQueryParameter(Calendars.ACCOUNT_NAME, account).appendQueryParameter(Calendars.ACCOUNT_TYPE, CalendarContract.ACCOUNT_TYPE_LOCAL).build()
        resolver.insert(uri, contentValuesOf(Calendars.ACCOUNT_NAME to account, Calendars.ACCOUNT_TYPE to CalendarContract.ACCOUNT_TYPE_LOCAL,
            Calendars.NAME to name, Calendars.CALENDAR_DISPLAY_NAME to name, Calendars.OWNER_ACCOUNT to account,
            Calendars.CALENDAR_COLOR to 0xFF1BADF8.toInt(), Calendars.CALENDAR_ACCESS_LEVEL to Calendars.CAL_ACCESS_OWNER,
            Calendars.CALENDAR_TIME_ZONE to TimeZone.getDefault().id, Calendars.VISIBLE to 1, Calendars.SYNC_EVENTS to 1))
        return find() ?: throw CalendarProblem("The phone didn't make the calendar")
    }

    private fun one(id: Long, from: Long, to: Long): JSONObject =
        events("${Events._ID}=$id", mapOf(id to instances(from, to, id).map { it.second })).firstOrNull() ?: throw CalendarProblem("The event is gone")

    /**
     * Leaves single times out of a repeating event. Android's way is an exception for each, but it ignores those until the
     * account has sent the event to its server, which never happens in a calendar that's only on this phone.
     */
    private fun takeOut(id: Long, times: List<Long>) {
        if (times.isEmpty()) return
        val uri = ContentUris.withAppendedId(Events.CONTENT_URI, id)
        val now = query(uri, arrayOf(Events._SYNC_ID, Events.EXDATE, Events.ALL_DAY, Events.DTSTART, Events.RRULE)) {
            contentValuesOf(Events._SYNC_ID to it.getString(0), Events.EXDATE to it.getString(1), Events.ALL_DAY to it.getInt(2),
                Events.DTSTART to it.getLong(3), Events.RRULE to it.getString(4))
        }.firstOrNull() ?: throw CalendarProblem("The event is gone")
        val before = now.getAsString(Events.EXDATE).orEmpty()
        val allDay = now.getAsInteger(Events.ALL_DAY) == 1
        if (now.getAsString(Events._SYNC_ID).isNullOrEmpty()) {
            val format = DateTimeFormatter.ofPattern(if (allDay) "yyyyMMdd" else "yyyyMMdd'T'HHmmss'Z'").withZone(ZoneOffset.UTC)
            // Lists in another time zone are on lines of their own.
            val all = (listOf(before).filter { it.isNotEmpty() } + times.joinToString(",") { format.format(Instant.ofEpochMilli(it)) }).joinToString("\n")
            // Android only works out the times again when the start and the rule are part of the change.
            if (resolver.update(uri, contentValuesOf(Events.EXDATE to all, Events.DTSTART to now.getAsLong(Events.DTSTART),
                    Events.RRULE to now.getAsString(Events.RRULE)), null, null) == 1) return
        } else if (times.all { resolver.insert(ContentUris.withAppendedId(Events.CONTENT_EXCEPTION_URI, id),
                contentValuesOf(Events.ORIGINAL_INSTANCE_TIME to it, Events.STATUS to Events.STATUS_CANCELED)) != null }) return
        throw CalendarProblem("The phone couldn't leave out one of the times")
    }

    private fun values(e: JSONObject, fields: List<String>) = ContentValues().apply {
        if ("title" in fields) put(Events.TITLE, e.optString("title"))
        if ("place" in fields) put(Events.EVENT_LOCATION, e.optString("place"))
        if ("notes" in fields) put(Events.DESCRIPTION, e.optString("notes"))
        if ("when" in fields) {
            val allDay = e.optBoolean("allDay")
            val start = e.getLong("start")
            val length = e.getLong("end") - start
            val rule = e.optString("rule")
            put(Events.ALL_DAY, if (allDay) 1L else 0L)
            put(Events.EVENT_TIMEZONE, if (allDay) "UTC" else e.optString("zone").ifEmpty { TimeZone.getDefault().id })
            put(Events.DTSTART, start)
            // Android wants a length for what repeats, and an end for what doesn't.
            if (rule.isEmpty()) { put(Events.DTEND, start + length); putNull(Events.DURATION); putNull(Events.RRULE) }
            else { putNull(Events.DTEND); put(Events.DURATION, if (allDay) "P${length / DAY}D" else "P${length / 1000}S"); put(Events.RRULE, rule) }
        }
    }

    companion object {
        private const val DAY = 86_400_000L
        private val ALL = listOf("title", "place", "notes", "when")

        /** "P1D", "PT1H30M" or Android's own "P3600S", in ms. */
        fun duration(text: String): Long {
            val m = Regex("""([+-]?)P(?:(\d+)W)?(?:(\d+)D)?T?(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?""").matchEntire(text.trim()) ?: return 0
            val (w, d, h, min, s) = m.groupValues.drop(2).map { it.toLongOrNull() ?: 0 }
            return ((((w * 7 + d) * 24 + h) * 60 + min) * 60 + s) * 1000 * (if (m.groupValues[1] == "-") -1 else 1)
        }
    }
}
