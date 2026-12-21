package com.photosync.android.link

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import org.json.JSONObject
import java.io.File
import java.util.UUID

/** Files waiting to go to the Mac. Kept as copies on disk, so they survive a restart and a Mac that's away. */
object Outbox {
    class Item(val id: String, val name: String, val file: File, val created: Long)

    private fun dir(context: Context) = File(context.filesDir, "outbox").apply { mkdirs() }

    fun add(context: Context, uri: Uri) {
        val resolver = context.contentResolver
        var name: String? = null
        runCatching {
            resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { if (it.moveToFirst()) name = it.getString(0) }
        }
        resolver.openInputStream(uri)!!.use { input -> add(context, name ?: uri.lastPathSegment ?: "File") { out -> input.copyTo(out) } }
    }

    fun add(context: Context, name: String, write: (java.io.OutputStream) -> Unit) {
        val id = UUID.randomUUID().toString()
        val data = File(dir(context), "$id.data")
        try {
            data.outputStream().use(write)
        } catch (e: Exception) { data.delete(); throw e }
        // The description comes last: an item without one doesn't count.
        File(dir(context), "$id.json").writeText(
            JSONObject().put("name", name).put("created", System.currentTimeMillis()).toString())
    }

    /** Oldest first. */
    fun items(context: Context): List<Item> = dir(context).listFiles { f -> f.name.endsWith(".json") }.orEmpty().mapNotNull { f ->
        runCatching {
            val j = JSONObject(f.readText())
            val id = f.name.removeSuffix(".json")
            Item(id, j.getString("name"), File(f.parentFile, "$id.data"), j.getLong("created")).takeIf { it.file.exists() }
        }.getOrNull()
    }.sortedBy { it.created }

    fun remove(context: Context, id: String) {
        File(dir(context), "$id.json").delete()
        File(dir(context), "$id.data").delete()
    }

    fun clear(context: Context) { dir(context).listFiles()?.forEach { it.delete() } }
}
