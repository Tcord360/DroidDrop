package com.photosync.android.dex

import org.json.JSONArray
import java.io.File
import java.io.RandomAccessFile

/**
 * Settings of the phone that are different while DeX is on the Mac. What they were is kept in a file, so they're also put
 * back when this was cut off: then it happens the next time.
 */
class Leftovers(private val shell: Shell, private val file: File = File("/data/local/tmp/droiddrop-dex.json")) {
    private var changed = JSONArray()
    private var claim: RandomAccessFile? = null

    /** Whether no other process is going to put things back. Until [unclaim], or until this process ends, none will. */
    fun claim(): Boolean {
        val f = RandomAccessFile("${file.path}.lock", "rw")
        if (runCatching { f.channel.tryLock() }.getOrNull() == null) { f.close(); return false }
        claim = f
        return true
    }
    fun unclaim() { claim?.close(); claim = null }

    fun change(table: String, name: String, value: String) {
        changed.put(JSONArray(listOf(table, name, shell.command("settings", "get", table, name))))
        file.writeText(changed.toString())
        shell.command("settings", "put", table, name, value)
    }

    fun putBack() {
        val all = runCatching { JSONArray(file.readText()) }.getOrNull() ?: return
        for (i in 0 until all.length()) {
            val (table, name, was) = List(3) { all.getJSONArray(i).getString(it) }
            if (was == "null") shell.command("settings", "delete", table, name) else shell.command("settings", "put", table, name, was)
        }
        file.delete()
        changed = JSONArray()
    }
}
