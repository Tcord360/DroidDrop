package com.photosync.android.control

/** Works out which keys turn what the Mac has into what the text field says now, also after autocorrect. */
object TextMirror {
    data class Change(val backspaces: Int, val text: String)

    fun change(before: String, after: String): Change {
        var same = before.commonPrefixWith(after).length
        // Never cut an emoji in half.
        if (same > 0 && Character.isHighSurrogate(before[same - 1])) same--
        val gone = before.substring(same)
        return Change(characters(gone), after.substring(same))
    }

    /** How many times someone would press Delete for [text]. */
    private fun characters(text: String): Int {
        val it = java.text.BreakIterator.getCharacterInstance()
        it.setText(text)
        var n = 0
        while (it.next() != java.text.BreakIterator.DONE) n++
        return n
    }
}
