package com.photosync.android.link

import com.photosync.android.link.BatteryAlerts.Alert
import org.junit.Assert.assertEquals
import org.junit.Test

class BatteryAlertsTest {
    private var alerts = BatteryAlerts()

    private fun news(percent: Int, charging: Boolean = false, low: Int = 20, high: Int = 80): Alert? {
        val (next, alert) = alerts.news(percent, charging, low, high)
        alerts = next
        return alert
    }

    @Test fun saysEachLevelOnce() {
        assertEquals(null, news(21))
        assertEquals(Alert.LOW, news(20))
        assertEquals(null, news(19))
        assertEquals(null, news(79, charging = true))
        assertEquals(Alert.HIGH, news(80, charging = true))
        assertEquals(null, news(81, charging = true))
    }

    @Test fun againOnlyAfterItMovedWellAway() {
        assertEquals(Alert.LOW, news(20))
        assertEquals(null, news(22))
        assertEquals(null, news(20))
        assertEquals(null, news(23))
        assertEquals(Alert.LOW, news(20))
    }

    @Test fun chargerAndSettings() {
        assertEquals(null, news(10, charging = true))
        assertEquals(null, news(100))
        assertEquals(null, news(10, low = 0))
        assertEquals(null, news(100, charging = true, high = 0))
        assertEquals(Alert.LOW, news(30, low = 40))
        assertEquals(Alert.LOW, news(30, low = 30))
        assertEquals(Alert.HIGH, news(100, charging = true, high = 100))
    }
}
