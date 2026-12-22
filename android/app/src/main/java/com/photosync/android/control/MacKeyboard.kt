package com.photosync.android.control

import android.content.Context
import android.text.Editable
import android.text.InputType
import android.text.TextWatcher
import android.view.KeyEvent
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputConnectionWrapper
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat

/**
 * The phone's own keyboard, typing on the Mac. An invisible text field takes what it types, so swiping,
 * dictation and autocorrect work, and every change to the field is passed on.
 */
class MacKeyboard(private val context: Context) {
    var onText: (TextMirror.Change) -> Unit = {}
    /** Delete while the field is empty: what's before the cursor is only on the Mac. */
    var onDelete: () -> Unit = {}

    private var sent = ""
    private var restarting = false
    private val manager get() = context.getSystemService(InputMethodManager::class.java)

    val field: EditText = object : EditText(context) {
        override fun onCreateInputConnection(info: EditorInfo): InputConnection? {
            val connection = super.onCreateInputConnection(info) ?: return null
            return object : InputConnectionWrapper(connection, true) {
                override fun deleteSurroundingText(before: Int, after: Int): Boolean {
                    if (before > 0 && isEmpty()) { onDelete(); return true }
                    return super.deleteSurroundingText(before, after)
                }

                override fun deleteSurroundingTextInCodePoints(before: Int, after: Int): Boolean {
                    if (before > 0 && isEmpty()) { onDelete(); return true }
                    return super.deleteSurroundingTextInCodePoints(before, after)
                }
            }
        }

        override fun onKeyDown(code: Int, event: KeyEvent): Boolean {
            if (code == KeyEvent.KEYCODE_DEL && isEmpty()) { onDelete(); return true }
            return super.onKeyDown(code, event)
        }

        private fun isEmpty() = text.isEmpty()

        // Always at the end: the Mac's cursor is there too.
        override fun onSelectionChanged(start: Int, end: Int) {
            val last = text?.length ?: return
            if (start != last || end != last) post { if (selectionStart != text.length) setSelection(text.length) }
        }
    }.apply {
        inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE
        // It may be a password: the keyboard shouldn't learn from it or cover the screen with it.
        imeOptions = EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING or EditorInfo.IME_FLAG_NO_EXTRACT_UI or EditorInfo.IME_FLAG_NO_FULLSCREEN
        background = null
        isCursorVisible = false
        alpha = 0f
        contentDescription = "Typing on your Mac"
        addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {}
            override fun afterTextChanged(s: Editable) {
                if (restarting) return
                val now = s.toString()
                val change = TextMirror.change(sent, now)
                sent = now
                if (change.backspaces > 0 || change.text.isNotEmpty()) onText(change)
                // After Return, earlier text can't be corrected any more. Not while the keyboard is still at it.
                if (now.endsWith('\n') || now.length > 400) post { startOver() }
            }
        })
    }

    /** The Mac's cursor may be somewhere else now, so autocorrect mustn't reach back to what was typed before. */
    fun startOver() {
        if (sent.isEmpty() && field.text.isEmpty()) return
        restarting = true
        sent = ""
        field.setText("")
        restarting = false
        manager.restartInput(field)
    }

    fun toggle() {
        val open = ViewCompat.getRootWindowInsets(field)?.isVisible(WindowInsetsCompat.Type.ime()) == true
        if (open) manager.hideSoftInputFromWindow(field.windowToken, 0)
        else { field.requestFocus(); manager.showSoftInput(field, InputMethodManager.SHOW_IMPLICIT) }
    }
}
