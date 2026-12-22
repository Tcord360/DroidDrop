package com.photosync.android.link

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class MacFilesTest {
    private fun file(name: String, kind: String = "file", modified: Long = 0) =
        MacFile(JSONObject().put("path", "home/$name").put("name", name).put("kind", kind).put("modified", modified))

    @Test fun sortsLikeFinder() {
        val all = listOf(file("Photo 10"), file("photo 2"), file("Zoo", "folder"), file("App", "package"), file("Photo 02b"))
        assertEquals(listOf("Zoo", "App", "photo 2", "Photo 02b", "Photo 10"), all.sortedWith(MacFile.BY_NAME).map { it.name })
        assertEquals(listOf("f", "new", "old"), listOf(file("old", modified = 1), file("new", modified = 2), file("f", "folder")).sortedWith(MacFile.BY_DATE).map { it.name })
    }

    @Test fun readsWhatTheMacSends() {
        val (disk, text) = MacFile.list(JSONArray("""[{"path":"disk-1","name":"Backup","free":5,"write":false},
            {"path":"home/a.txt","name":"a.txt","kind":"file","size":3,"modified":1000,"write":true,"rev":"1-3-1"}]"""))
        assertTrue(disk.isFolder && !disk.writable)
        assertTrue(text.isFile && text.writable)
        assertEquals("1-3-1", text.rev)
        assertEquals("home", MacFile.parent(text.path))
        assertEquals("", MacFile.parent(disk.path))
        assertNull(MacInfo(JSONObject()).files) // a Mac with an older DroidDrop
    }
}
