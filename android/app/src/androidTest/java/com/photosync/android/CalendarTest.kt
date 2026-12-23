package com.photosync.android

import android.Manifest
import android.content.ContentUris
import android.net.Uri
import android.provider.CalendarContract
import android.provider.CalendarContract.Attendees
import android.provider.CalendarContract.Calendars
import android.provider.CalendarContract.Events
import android.util.Log
import androidx.core.content.contentValuesOf
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.rule.GrantPermissionRule
import com.photosync.android.calendar.CalendarProblem
import com.photosync.android.calendar.PhoneCalendars
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** Android's own calendar storage, with a calendar that's made for each test and removed after it. No other calendar is written to. */
@RunWith(AndroidJUnit4::class)
class CalendarTest {
    @get:Rule val permissions: GrantPermissionRule = GrantPermissionRule.grant(Manifest.permission.READ_CALENDAR, Manifest.permission.WRITE_CALENDAR)

    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private val resolver = context.contentResolver
    private val phone = PhoneCalendars(context)
    private val hour = 3_600_000L
    private val day = 24 * hour
    private val today = System.currentTimeMillis() / day * day
    private val from = today - 30 * day
    private val to = today + 100 * day
    private var calendar = ""

    /** An emulator that has only just started may still be setting its calendar storage up. */
    @Before fun make() {
        val end = System.currentTimeMillis() + 30_000
        while (calendar.isEmpty()) {
            try { calendar = phone.make(NAME).getString("id") } catch (e: Exception) {
                Log.w("CalendarTest", "No calendar yet", e)
                if (System.currentTimeMillis() > end) throw e
                Thread.sleep(1000)
            }
        }
    }

    /** As the account of the test's calendar, which may do more than apps. */
    private fun asAccount(uri: Uri) = uri.buildUpon().appendQueryParameter(CalendarContract.CALLER_IS_SYNCADAPTER, "true")
        .appendQueryParameter(Calendars.ACCOUNT_NAME, "DroidDrop").appendQueryParameter(Calendars.ACCOUNT_TYPE, CalendarContract.ACCOUNT_TYPE_LOCAL).build()

    @After fun remove() {
        if (calendar.isEmpty()) return // Why is what the test should say.
        assertEquals(1, resolver.delete(asAccount(Calendars.CONTENT_URI), "${Calendars._ID}=? AND ${Calendars.NAME}=?", arrayOf(calendar, NAME)))
    }

    private fun event(title: String, start: Long = today + 9 * hour, minutes: Long = 60) = JSONObject().put("id", "mac").put("cal", "mac").put("title", title)
        .put("place", "Main St 1").put("notes", "Bring\nthe card").put("allDay", false).put("start", start).put("end", start + minutes * 60_000)
        .put("zone", "Europe/Amsterdam").put("rule", "").put("alerts", JSONArray(listOf(10)))

    private fun mine() = phone.read(from, to).filter { it.getString("cal") == calendar }
    private fun JSONObject.times(key: String) = getJSONArray(key).let { a -> (0 until a.length()).map(a::getLong) }
    private fun dates(vararg days: Int) = days.map { today + it * day + 9 * hour }

    @Test fun aCalendarOfItsOwnIsMadeOnce() {
        assertEquals(calendar, phone.make(NAME).getString("id"))
        val l = phone.list()
        val c = (0 until l.length()).map(l::getJSONObject).single { it.getString("name") == NAME }
        assertTrue(c.getBoolean("writable") && c.getBoolean("own") && c.getBoolean("local"))
    }

    @Test fun anEventComesBackAsItWas() {
        val saved = phone.add(event("Dentist"), calendar, from, to)
        val read = mine().single()
        assertEquals(saved.toString(), read.toString())
        for (key in listOf("title", "place", "notes", "allDay", "start", "end", "zone", "rule", "alerts")) assertEquals(key, event("Dentist").get(key).toString(), read.get(key).toString())
        assertFalse(read.optBoolean("people") || read.getBoolean("off"))
    }

    @Test fun aWholeDayStaysTheSameDate() {
        val e = phone.add(event("Birthday").put("allDay", true).put("start", today).put("end", today + 2 * day).put("zone", "UTC"), calendar, from, to)
        assertEquals(listOf(today, today + 2 * day), listOf(e.getLong("start"), e.getLong("end")))
        assertTrue(e.getBoolean("allDay"))
    }

    @Test fun aRepeatingEventKeepsItsGaps() {
        val e = phone.add(event("Class").put("rule", "FREQ=WEEKLY;COUNT=6").put("dates", JSONArray(dates(0, 7, 21, 28))), calendar, from, to)
        assertEquals(dates(0, 7, 21, 28), e.times("dates"))
        assertEquals("FREQ=WEEKLY;COUNT=6", e.getString("rule"))
        // The gaps aren't events, and not something that was moved.
        val read = mine().single()
        assertFalse(read.has("moved"))
        assertEquals(e.toString(), read.toString())
    }

    @Test fun gapsInWholeDaysAndMoreOfThemLater() {
        fun at(vararg days: Int) = days.map { today + it * day }
        val e = phone.add(event("Bins").put("allDay", true).put("start", today).put("end", today + day).put("zone", "UTC").put("rule", "FREQ=DAILY;COUNT=5")
            .put("dates", JSONArray(at(0, 1, 3, 4))), calendar, from, to)
        assertEquals(at(0, 1, 3, 4), e.times("dates"))
        assertEquals(at(0, 3, 4), phone.change(e, emptyList(), at(1), from, to).times("dates"))
    }

    @Test fun oneMovedTimeIsAnEventByItself() {
        val id = phone.add(event("Class").put("rule", "FREQ=WEEKLY;COUNT=4").put("dates", JSONArray(dates(0, 7, 14, 21))), calendar, from, to).getString("id")
        // Android only counts exceptions of events that an account has sent to its server.
        assertEquals(1, resolver.update(asAccount(ContentUris.withAppendedId(Events.CONTENT_URI, id.toLong())), contentValuesOf(Events._SYNC_ID to "abc"), null, null))
        // As a calendar app does it.
        resolver.insert(ContentUris.withAppendedId(Events.CONTENT_EXCEPTION_URI, id.toLong()),
            contentValuesOf(Events.ORIGINAL_INSTANCE_TIME to dates(7)[0], Events.DTSTART to dates(8)[0]))
        val (series, single) = mine().partition { it.getString("rule").isNotEmpty() }.let { it.first.single() to it.second.single() }
        assertEquals(dates(0, 14, 21), series.times("dates"))
        assertEquals(dates(7), series.times("moved"))
        assertEquals(dates(8)[0], single.getLong("start"))
        assertTrue(single.getString("id").startsWith("$id/"))
        // The Mac moved another one: it's left out here, and added by itself.
        assertEquals(dates(0, 21), phone.change(series, emptyList(), dates(14), from, to).times("dates"))
    }

    @Test fun changesOnlyWhatChanged() {
        val e = phone.add(event("Call"), calendar, from, to)
        phone.change(JSONObject(e.toString()).put("title", "Call Bob").put("notes", "not this"), listOf("title"), emptyList(), from, to)
        var now = mine().single()
        assertEquals(listOf("Call Bob", "Bring\nthe card"), listOf(now.getString("title"), now.getString("notes")))
        // Once, every week, and once again.
        now = phone.change(now.put("rule", "FREQ=WEEKLY;COUNT=3"), listOf("when"), emptyList(), from, to)
        assertEquals(dates(0, 7, 14), now.times("dates"))
        now = phone.change(now.put("rule", "").put("start", dates(2)[0]).put("end", dates(2)[0] + hour), listOf("when"), emptyList(), from, to)
        assertFalse(now.has("dates"))
        assertEquals(dates(2)[0], mine().single().getLong("start"))
    }

    @Test fun anEventWithOtherPeopleIsNeverTouched() {
        val e = phone.add(event("Meeting"), calendar, from, to)
        resolver.insert(Attendees.CONTENT_URI, contentValuesOf(Attendees.EVENT_ID to e.getString("id").toLong(), Attendees.ATTENDEE_EMAIL to "bob@example.com",
            Attendees.ATTENDEE_RELATIONSHIP to Attendees.RELATIONSHIP_ATTENDEE, Attendees.ATTENDEE_TYPE to Attendees.TYPE_REQUIRED, Attendees.ATTENDEE_STATUS to 0))
        assertTrue(mine().single().getBoolean("people"))
        assertThrows(CalendarProblem::class.java) { phone.change(e, listOf("title"), emptyList(), from, to) }
        assertThrows(CalendarProblem::class.java) { phone.remove(e) }
        assertEquals("Meeting", mine().single().getString("title"))
    }

    @Test fun onlyDeletesWhatThePersonSaw() {
        val a = phone.add(event("Swim"), calendar, from, to)
        val b = phone.add(event("Swim"), calendar, from, to)
        phone.change(JSONObject(a.toString()).put("title", "Swim, bring towel"), listOf("title"), emptyList(), from, to)
        assertThrows(CalendarProblem::class.java) { phone.remove(a) }
        assertEquals(2, mine().size)
        phone.remove(b)
        assertEquals("Swim, bring towel", mine().single().getString("title"))
    }

    @Test fun eventsOutsideTheWindowAreFoundByTheirNumber() {
        val e = phone.add(event("Later", to + 50 * day), calendar, from, to)
        assertTrue(mine().isEmpty())
        assertEquals("Later", phone.read(from, to, listOf(e.getString("id"))).single { it.getString("cal") == calendar }.getString("title"))
    }

    @Test fun durations() {
        assertEquals(listOf(3_600_000L, day, 5_400_000L, 7 * day, 0L), listOf("P3600S", "P1D", "PT1H30M", "P1W", "").map(PhoneCalendars::duration))
    }

    private companion object { const val NAME = "DroidDrop test" }
}
