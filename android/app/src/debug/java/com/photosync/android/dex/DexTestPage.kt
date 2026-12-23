package com.photosync.android.dex

import android.annotation.SuppressLint
import android.app.Activity
import android.os.Bundle
import android.view.Gravity
import android.view.MotionEvent
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.TextView

/** Says what the mouse and keyboard from the Mac do, so dex_e2e.py can read it from the screen. */
@SuppressLint("SetTextI18n")
class DexTestPage : Activity() {
    private lateinit var pointer: TextView

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        pointer = TextView(this).apply { text = "pointer nowhere" }
        val button = Button(this).apply {
            text = "not clicked"
            isAllCaps = false
            setOnClickListener { text = "clicked" }
        }
        val field = EditText(this).apply { setSingleLine() }
        setContentView(FrameLayout(this).apply {
            addView(pointer, FrameLayout.LayoutParams(600, 80, Gravity.CENTER_HORIZONTAL or Gravity.BOTTOM))
            addView(button, FrameLayout.LayoutParams(300, 120, Gravity.CENTER))
            addView(field, FrameLayout.LayoutParams(600, 120, Gravity.CENTER).apply { topMargin = 300 })
        })
    }

    override fun dispatchGenericMotionEvent(e: MotionEvent): Boolean {
        if (e.actionMasked == MotionEvent.ACTION_HOVER_MOVE) pointer.text = "pointer ${e.rawX.toInt()} ${e.rawY.toInt()}"
        return super.dispatchGenericMotionEvent(e)
    }
}
