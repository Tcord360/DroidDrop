package com.photosync.android.link

/**
 * When the Mac's battery level is worth a notification: once when it's down to the low level, and once
 * when it has charged to the high one. It says it again only after the level moved well away.
 * [lowSaid] and [highSaid] are the levels that were said, so a changed setting counts anew.
 */
data class BatteryAlerts(val lowSaid: Int = 0, val highSaid: Int = 0) {
    enum class Alert { LOW, HIGH }

    /** What to remember, and what to say now. A level of 0 is off. */
    fun news(percent: Int, charging: Boolean, low: Int, high: Int): Pair<BatteryAlerts, Alert?> {
        var next = BatteryAlerts(
            if (lowSaid != low || percent >= low + SLACK) 0 else lowSaid,
            if (highSaid != high || percent <= high - SLACK) 0 else highSaid,
        )
        var alert: Alert? = null
        if (low > 0 && !charging && percent <= low && next.lowSaid == 0) { next = next.copy(lowSaid = low); alert = Alert.LOW }
        if (high > 0 && charging && percent >= high && next.highSaid == 0) { next = next.copy(highSaid = high); alert = Alert.HIGH }
        return next to alert
    }

    private companion object { const val SLACK = 3 }
}
