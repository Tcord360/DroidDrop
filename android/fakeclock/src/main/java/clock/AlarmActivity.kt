package clock

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.view.Gravity
import android.view.MotionEvent
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView

/**
 * An alarm that fills the screen and only stops for its own buttons, like Samsung's newer Clock. With "swipe" they have
 * to be dragged away.
 */
class AlarmActivity : Activity() {
    companion object { var shown: AlarmActivity? = null }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        shown = this
        val title = intent.getStringExtra("title")!!
        startForegroundService(Intent(this, AlarmService::class.java).putExtra("title", title).putExtra("deaf", true))
        val swipe = intent.getBooleanExtra("swipe", false)
        setContentView(LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            addView(TextView(context).apply { text = title; textSize = 40f })
            for ((name, dismiss) in listOf("Snooze" to false, "Dismiss" to true)) addView(if (swipe) handle(name, dismiss) else
                Button(context).apply { text = name; setOnClickListener { press(dismiss) } }, LinearLayout.LayoutParams(400, 250))
        })
    }

    private fun handle(name: String, dismiss: Boolean) = TextView(this).apply {
        text = name
        gravity = Gravity.CENTER
        var from = 0f
        setOnTouchListener { _, e ->
            if (e.action == MotionEvent.ACTION_DOWN) from = e.rawX
            if (e.action == MotionEvent.ACTION_UP && kotlin.math.abs(e.rawX - from) > 200) press(dismiss)
            true
        }
    }

    private fun press(dismiss: Boolean) {
        startService(Intent(this, AlarmService::class.java).setAction(if (dismiss) "stop" else "snooze"))
        finish()
    }

    override fun onDestroy() { if (shown === this) shown = null; super.onDestroy() }
}
