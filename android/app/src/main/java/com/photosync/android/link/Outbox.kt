package com.photosync.android.link

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import kotlinx.coroutines.flow.MutableStateFlow
import org.json.JSONObject
import java.io.File
import java.util.UUID

/** Files waiting to go to the Mac. Kept as copies on disk, so they survive a restart and a Mac that's away. */
object Outbox {
    /**
     * With [auto] it goes by itself on the next connection, otherwise only when the person says so. With [slow] it may go
     * over Bluetooth; otherwise it waits for something faster.
     */
    class Item(val id: String, val name: String, val file: File, val created: Long, val auto: Boolean, val slow: Boolean = false) { val size: Long = file.length() }

    /** Goes up when something changed. */
    val version = MutableStateFlow(0)

    private fun dir(context: Context) = File(context.filesDir, "outbox").apply { mkdirs() }

    /** Gives the id. */
    fun add(context: Context, uri: Uri, auto: Boolean): String {
        val resolver = context.contentResolver
        var name: String? = null
        runCatching {
            resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { if (it.moveToFirst()) name = it.getString(0) }
        }
        return resolver.openInputStream(uri)!!.use { input -> add(context, name ?: uri.lastPathSegment ?: "File", auto) { out -> input.copyTo(out) } }
    }

    fun add(context: Context, name: String, auto: Boolean, write: (java.io.OutputStream) -> Unit): String {
        val id = UUID.randomUUID().toString()
        val data = File(dir(context), "$id.data")
        try {
            data.outputStream().use(write)
        } catch (e: Exception) { data.delete(); throw e }
        // The description comes last: an item without one doesn't count.
        describe(context, id, JSONObject().put("name", name).put("created", System.currentTimeMillis()).put("auto", auto))
        return id
    }

    /** Written next to it and then renamed, so nobody reads half of it. */
    private fun describe(context: Context, id: String, about: JSONObject) {
        val new = File(dir(context), "$id.new")
        new.writeText(about.toString())
        new.renameTo(File(dir(context), "$id.json"))
        changed()
    }

    fun setAuto(context: Context, ids: Collection<String>, auto: Boolean) = ids.forEach { id ->
        runCatching { describe(context, id, JSONObject(File(dir(context), "$id.json").readText()).put("auto", auto)) }
    }

    fun setSlow(context: Context, ids: Collection<String>) = ids.forEach { id ->
        runCatching { describe(context, id, JSONObject(File(dir(context), "$id.json").readText()).put("slow", true)) }
    }

    /** Oldest first. */
    fun items(context: Context): List<Item> = dir(context).listFiles { f -> f.name.endsWith(".json") }.orEmpty().mapNotNull { f ->
        runCatching {
            val j = JSONObject(f.readText())
            val id = f.name.removeSuffix(".json")
            Item(id, j.getString("name"), File(f.parentFile, "$id.data"), j.getLong("created"), j.optBoolean("auto", true), j.optBoolean("slow")).takeIf { it.file.exists() }
        }.getOrNull()
    }.sortedBy { it.created }

    /** "photo.jpg" or "3 files" */
    fun describe(items: List<Item>): String = items.singleOrNull()?.name ?: "${items.size} files"

    fun remove(context: Context, id: String) {
        File(dir(context), "$id.json").delete()
        File(dir(context), "$id.data").delete()
        changed()
    }

    fun clear(context: Context) { dir(context).listFiles()?.forEach { it.delete() }; changed() }

    @Synchronized private fun changed() { version.value++ }
}
