package com.photosync.android.link

import android.annotation.SuppressLint
import android.content.Context
import android.os.Build
import android.telephony.TelephonyManager

/** The mobile network's bars and kind, for the Mac's menu. */
data class MobileSignal(val level: Int, val kind: String?) {
    companion object {
        /** Null without a SIM, and before Android 9, which doesn't say how strong the signal is. */
        fun read(context: Context): MobileSignal? {
            if (Build.VERSION.SDK_INT < 28) return null
            return runCatching {
                val phone = context.getSystemService(TelephonyManager::class.java) ?: return null
                if (phone.simState != TelephonyManager.SIM_STATE_READY) return null
                val level = phone.signalStrength?.level ?: return null
                MobileSignal(level.coerceIn(0, 4), kind(phone))
            }.getOrNull()
        }

        /** Android 13 and up tell the kind without asking the person for anything. */
        @SuppressLint("MissingPermission")
        private fun kind(phone: TelephonyManager): String? {
            if (Build.VERSION.SDK_INT < 33) return null
            return name(runCatching { phone.dataNetworkType }.getOrNull() ?: return null)
        }

        fun name(type: Int): String? = when (type) {
            TelephonyManager.NETWORK_TYPE_NR -> "5G"
            TelephonyManager.NETWORK_TYPE_LTE -> "4G"
            TelephonyManager.NETWORK_TYPE_UMTS, TelephonyManager.NETWORK_TYPE_HSDPA, TelephonyManager.NETWORK_TYPE_HSUPA,
            TelephonyManager.NETWORK_TYPE_HSPA, TelephonyManager.NETWORK_TYPE_HSPAP, TelephonyManager.NETWORK_TYPE_TD_SCDMA,
            TelephonyManager.NETWORK_TYPE_EVDO_0, TelephonyManager.NETWORK_TYPE_EVDO_A, TelephonyManager.NETWORK_TYPE_EVDO_B,
            TelephonyManager.NETWORK_TYPE_EHRPD -> "3G"
            TelephonyManager.NETWORK_TYPE_GPRS, TelephonyManager.NETWORK_TYPE_EDGE, TelephonyManager.NETWORK_TYPE_GSM,
            TelephonyManager.NETWORK_TYPE_CDMA, TelephonyManager.NETWORK_TYPE_1xRTT -> "2G"
            else -> null
        }
    }
}
