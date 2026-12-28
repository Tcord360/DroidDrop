package com.photosync.android.link

import org.junit.Assert.*
import org.junit.Test

class MacNoteTest {
    private val note = MacNote("k", "Messages", "Anna", "", "Are you there?", 0)

    @Test fun knowsWhatThePhoneShowsAlready() {
        assertTrue(note.isTwinOf("Anna", "Are you there?"))
        assertTrue(note.isTwinOf("Anna", "Anna: Are you there?"))
        assertTrue(note.isTwinOf("Anna Smith", "Are you there?"))
        assertFalse(note.isTwinOf("Ben", "Ok"))
        assertFalse(note.isTwinOf("Anna", "Where are you?"))
        assertFalse(note.copy(text = "").isTwinOf("Anna", ""))
    }

    @Test fun showsTheAppWhenThereIsNoTitle() {
        assertEquals("Messages", note.copy(title = "").heading)
        assertEquals("Sub\nAre you there?", note.copy(sub = "Sub").body)
    }
}
