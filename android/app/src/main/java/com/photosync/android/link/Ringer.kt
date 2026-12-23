package com.photosync.android.link

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.MediaPlayer
import android.media.RingtoneManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.util.Log

/**
 * Makes the phone findable: the alarm sound at full volume, also when the phone is on silent. Main thread only.
 * Not [loud] leaves the volume of alarms as it is.
 */
class Ringer(private val context: Context, private val loud: Boolean = true, private val seconds: Int = 60, private val onChange: (Boolean) -> Unit) {
    private val main = Handler(Looper.getMainLooper())
    private val audio = context.getSystemService(AudioManager::class.java)
    private var player: MediaPlayer? = null
    private var oldVolume: Int? = null
    private val timeUp = Runnable { stop() }

    var isRinging = false
        private set

    private val vibrator: Vibrator
        get() = if (Build.VERSION.SDK_INT >= 31) context.getSystemService(VibratorManager::class.java).defaultVibrator
                else @Suppress("DEPRECATION") (context.getSystemService(Context.VIBRATOR_SERVICE) as Vibrator)

    fun start() {
        if (isRinging) return
        isRinging = true
        // Alarms are heard on silent and, normally, in Do Not Disturb.
        if (loud) runCatching {
            oldVolume = audio.getStreamVolume(AudioManager.STREAM_ALARM)
            audio.setStreamVolume(AudioManager.STREAM_ALARM, audio.getStreamMaxVolume(AudioManager.STREAM_ALARM), 0)
        }
        val attributes = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ALARM)
            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build()
        // Someone can have "None" as alarm sound; then the ringtone will do.
        for (type in listOf(RingtoneManager.TYPE_ALARM, RingtoneManager.TYPE_RINGTONE, RingtoneManager.TYPE_NOTIFICATION)) {
            val uri = RingtoneManager.getActualDefaultRingtoneUri(context, type) ?: RingtoneManager.getDefaultUri(type) ?: continue
            val p = MediaPlayer()
            try {
                p.setAudioAttributes(attributes)
                p.setDataSource(context, uri)
                p.isLooping = true
                p.prepare()
                p.start()
                player = p
                break
            } catch (e: Exception) { p.release(); Log.w("Link", "Can't play $uri: $e") }
        }
        runCatching { vibrator.vibrate(VibrationEffect.createWaveform(longArrayOf(0, 600, 400), 0), attributes) }
        main.postDelayed(timeUp, seconds * 1000L)
        onChange(true)
    }

    fun stop() {
        if (!isRinging) return
        isRinging = false
        main.removeCallbacks(timeUp)
        player?.let { runCatching { it.stop() }; it.release() }
        player = null
        runCatching { vibrator.cancel() }
        oldVolume?.let { runCatching { audio.setStreamVolume(AudioManager.STREAM_ALARM, it, 0) } }
        oldVolume = null
        onChange(false)
    }
}
