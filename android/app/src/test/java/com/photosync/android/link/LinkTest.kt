package com.photosync.android.link

import android.app.Notification
import com.photosync.android.clip.ClipMessage
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.io.ByteArrayOutputStream

class LinkTest {
    private class Memory : FileReceiver.Target {
        override val output = ByteArrayOutputStream()
        var finished = false
        var abandoned = false
        override fun finish() { finished = true }
        override fun abandon() { abandoned = true }
    }

    private fun m(type: String, payload: ByteArray = ByteArray(0), size: Int = 0) =
        ClipMessage(JSONObject().put("t", type).put("id", "1").put("name", "../a:b.txt").put("size", size), payload)

    @Test fun putsAFileTogether() {
        val made = ArrayList<Memory>()
        var name = ""
        val r = FileReceiver { name = it; Memory().also(made::add) }
        assertNull(r.handle(m("file-begin", size = 5)))
        assertEquals("a_b.txt", name)
        assertNull(r.handle(m("file-data", "hel".toByteArray())))
        assertNull(r.handle(m("file-data", "lo".toByteArray())))
        assertEquals("file-ok", r.handle(m("file-end"))!!.getString("t"))
        assertEquals("hello", made.single().output.toString())
        assertTrue(made.single().finished && !made.single().abandoned)
        // The Mac missed the answer and sends it again: confirmed, not saved twice.
        assertEquals("file-ok", r.handle(m("file-begin", size = 5))!!.getString("t"))
        assertEquals(1, made.size)
    }

    @Test fun aSlowConnectionHearsHowMuchArrived() {
        val r = FileReceiver { Memory() }
        r.handle(ClipMessage(JSONObject().put("t", "file-begin").put("id", "1").put("name", "a").put("size", 5).put("ack", true), ByteArray(0)))
        val answer = r.handle(m("file-data", "hel".toByteArray()))!!
        assertEquals("file-got 3", "${answer.getString("t")} ${answer.getLong("got")}")

        var connected = true
        val pace = Pace("1") { connected }
        pace.await(Pace.UNDERWAY.toLong()) // that much may be underway
        val waits = kotlin.concurrent.thread { pace.await(Pace.UNDERWAY + 5L) }
        Thread.sleep(200); assertTrue(waits.isAlive)
        pace.heard(ClipMessage(JSONObject().put("id", "2").put("got", 100), ByteArray(0)))
        Thread.sleep(200); assertTrue("another file", waits.isAlive)
        pace.heard(ClipMessage(JSONObject().put("id", "1").put("got", 5), ByteArray(0)))
        waits.join(2_000); assertFalse(waits.isAlive)
        connected = false
        assertThrows(java.io.IOException::class.java) { pace.await(1_000_000) }
    }

    @Test fun incompleteFilesAreThrownAway() {
        val made = ArrayList<Memory>()
        val r = FileReceiver { Memory().also(made::add) }
        r.handle(m("file-begin", size = 5))
        r.handle(m("file-data", "hel".toByteArray()))
        assertEquals("file-error", r.handle(m("file-end"))!!.getString("t"))
        assertTrue(made[0].abandoned && !made[0].finished)
        r.handle(m("file-begin", size = 5))
        r.reset()
        assertTrue(made[1].abandoned)
        assertEquals("file-error", FileReceiver { throw java.io.IOException("full") }.handle(m("file-begin"))!!.getString("t"))
    }

    @Test fun onlyRealNotificationsGoToTheMac() {
        val normal = 3
        assertTrue(NoteFilter.wanted(false, Notification.FLAG_AUTO_CANCEL, Notification.CATEGORY_MESSAGE, normal))
        assertFalse("our own", NoteFilter.wanted(true, 0, null, normal))
        assertFalse("ongoing", NoteFilter.wanted(false, Notification.FLAG_ONGOING_EVENT, null, normal))
        assertFalse("group header", NoteFilter.wanted(false, Notification.FLAG_GROUP_SUMMARY, null, normal))
        assertFalse("music player", NoteFilter.wanted(false, 0, Notification.CATEGORY_TRANSPORT, normal))
        assertFalse("silent", NoteFilter.wanted(false, 0, null, 2))
    }

    @Test fun theChoiceOfAppsAlsoCoversNewOnes() {
        var c = NoteChoice.all(true)
        assertTrue(c.sends("a")); assertEquals("All apps", c.summary())
        c = c.with("a", false).with("b", false).with("b", true)
        assertTrue(!c.sends("a") && c.sends("b") && c.sends("new")); assertEquals("All except 1", c.summary())
        c = NoteChoice.all(false).with("a", true)
        assertTrue(c.sends("a") && !c.sends("new")); assertEquals("1 app", c.summary())
        assertEquals("No apps", c.with("a", false).summary())
    }

    @Test fun findsAnAppsWebsite() {
        fun pick(pkg: String, vararg hosts: String, country: String = "NL") = AppSite.pick(pkg, hosts.associate { it.removeSuffix("?") to !it.endsWith("?") }, country)
        assertEquals("www.marktplaats.nl", pick("nl.marktplaats.android", "link.marktplaats.nl", "marktplaats.nl", "www.marktplaats.nl"))
        assertEquals("www.amazon.nl", pick("com.amazon.mShop.android.shopping", "www.amazon.com", "www.amazon.nl", "amazon.nl", "www.amazon.de"))
        assertEquals("www.bbc.co.uk", pick("bbc.mobile.news.ww", "www.bbc.co.uk", "bbc.app.link"))
        assertEquals("a name of its own, but no doubt", "www.rabobank.nl", pick("nl.rabomobiel", "www.rabobank.nl", "bankieren.rabobank.nl"))
        assertNull("which one?", pick("com.example.thing", "one.com", "two.com"))
        assertNull("nobody checked it", pick("com.example.thing", "one.com?"))
        assertNull(pick("com.shop.thing", "thing.app.link", "*.thing.com"))
    }

    @Test fun readsWhatTheMacSaysAboutItself() {
        val mac = MacInfo.parse("""{"t":"mac","model":"MacBook Air (13-inch, M3, 2024)","memory":17179869184,"disk":494384795648,
            "free":212700000000,"screens":[{"builtin":true,"inches":13.6,"width":2560,"height":1664},{"name":"TV","width":1920,"height":1080}]}""")!!
        assertEquals("16 GB", mac.memory)
        assertEquals("213 GB of 494 GB", "${MacInfo.size(mac.free)} of ${MacInfo.size(mac.disk)}")
        assertEquals(listOf(MacInfo.Screen("Built-in screen", "13.6-inch", "2560 × 1664"), MacInfo.Screen("TV", "1920 × 1080", "")), mac.screens)
        assertTrue(mac.isLaptop)
        assertEquals("2 TB", MacInfo.size(2_000_000_000_000))
        val empty = MacInfo.parse("{}")!!
        assertEquals("Downloads", empty.inbox)
        assertEquals("From my phone", MacInfo.parse("""{"inbox":"From my phone"}""")!!.inbox)
        assertTrue(empty.model == null && empty.memory == null && empty.screens.isEmpty() && empty.disk == 0L)
        assertEquals(null, MacInfo.parse("not json"))
    }

    @Test fun knowsWhichAlarmRings() {
        val samsung = AlarmNote.SAMSUNG
        val google = "com.google.android.deskclock"
        val on = Notification.FLAG_ONGOING_EVENT
        val service = Notification.FLAG_NO_CLEAR or Notification.FLAG_FOREGROUND_SERVICE
        val alarm = Notification.CATEGORY_ALARM
        fun of(pkg: String, category: String?, flags: Int, channel: String?, full: Boolean) = AlarmNote.of(pkg, category, flags, channel, full)
        assertEquals(AlarmNote.RINGING, of(samsung, alarm, on, "notification_channel_firing_alarm_and_timer", false))
        assertEquals(AlarmNote.RINGING, of(samsung, alarm, on, "notification_channel_firing_alarm_and_timer_in_dex", false))
        assertEquals("Samsung's timer", AlarmNote.OTHER, of(samsung, null, on, "notification_channel_firing_alarm_and_timer_in_dex", false))
        assertEquals(AlarmNote.SNOOZED, of(samsung, alarm, on, "notification_channel_snoozed_alarm", false))
        assertEquals(AlarmNote.OTHER, of(samsung, alarm, on, "notification_channel_other", false))
        assertEquals(AlarmNote.RINGING, of(google, alarm, on, "Firing", true))
        assertEquals("Android 14 and newer", AlarmNote.RINGING, of(google, alarm, service, "Firing", true))
        assertEquals("a running timer", AlarmNote.OTHER, of(google, alarm, on, "Timers", false))
        assertEquals(AlarmNote.SNOOZED, of(google, Notification.CATEGORY_EVENT, on, "Snoozed", false))
        assertEquals("another clock app", AlarmNote.RINGING, of("org.example.clock", alarm, on, null, true))
        assertEquals("a reminder", AlarmNote.OTHER, of("org.example.todo", alarm, Notification.FLAG_AUTO_CANCEL, null, true))
    }

    @Test fun findsTheButtonsOnTheClocksScreen() {
        fun thing(id: String, label: String, clickable: Boolean = false) = AlarmScreen.Thing(id, label, clickable)
        val screen = listOf(thing("root", ""), thing("title", "Stop working"), thing("time", "7:00"), thing("a", "Snooze"), thing("b", "Snooze", true), thing("c", "Dismiss", true))
        assertEquals(5, AlarmScreen.find(screen, "Stop working", dismiss = true))
        assertEquals(4, AlarmScreen.find(screen, "Stop working", dismiss = false))
        assertEquals("by its id", 1, AlarmScreen.find(listOf(thing("time", "7:00"), thing("alarm_dismiss_button", "")), "Alarm", dismiss = true))
        assertNull(AlarmScreen.find(listOf(thing("time", "7:00"), thing("snooze", "")), "Alarm", dismiss = true))
        assertNull("the alarm's name", AlarmScreen.find(listOf(thing("title", "Stop")), "Stop", dismiss = true))
    }

    @Test fun findsTheAlarmsButtons() {
        assertEquals(0, AlarmButtons.find(listOf("Snooze", "Stop"), dismiss = false))
        assertEquals(1, AlarmButtons.find(listOf("Snooze", "Stop"), dismiss = true))
        assertEquals(0, AlarmButtons.find(listOf("Sluiten", "Snoozen"), dismiss = true))
        assertEquals("the other one", 1, AlarmButtons.find(listOf("Snooze", "Klaar"), dismiss = true))
        assertEquals("the other one", 0, AlarmButtons.find(listOf("Later", "Dismiss"), dismiss = false))
        assertNull(AlarmButtons.find(listOf("A", "B"), dismiss = true))
        assertNull(AlarmButtons.find(listOf("Dismiss"), dismiss = false))
        assertNull(AlarmButtons.find(emptyList(), dismiss = true))
    }
}
