package com.photosync.android.link

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.util.Log
import androidx.core.app.NotificationCompat
import com.photosync.android.R
import kotlinx.coroutines.flow.MutableStateFlow
import org.json.JSONObject
import java.io.File
import java.io.InputStream
import java.util.UUID
import java.util.concurrent.Executors

/**
 * What was changed or added on the phone and has to go to the Mac. It's kept here until the Mac has all of it, so a lost
 * connection or a restart loses nothing. What the Mac refuses ends up in Download on this phone.
 */
object MacEdits {
    private const val CHANNEL = "mac-files"

    /** [name] is set for a new file in the folder [path]; otherwise [path] is the file that was edited, when it was at [rev]. */
    class Edit(val id: String, val path: String, val name: String?, val rev: String?, val created: Long, val data: File) {
        val title get() = name ?: path.substringAfterLast('/')
        fun json() = JSONObject().put("path", path).putOpt("name", name).putOpt("rev", rev).put("created", created)
    }

    /** Names of what's waiting or on its way. */
    val waiting = MutableStateFlow<List<String>>(emptyList())
    /** Counts what arrived, so lists know when to look again. */
    val arrived = MutableStateFlow(0)

    private val sender = Executors.newSingleThreadExecutor()
    /** What a file's rev became by saving an edit, for edits that began before that. */
    private val became = HashMap<Pair<String, String>, String>()
    @Volatile private var all: List<Edit>? = null

    private fun dir(context: Context) = File(context.filesDir, "mac-edits").apply { mkdirs() }

    /** An empty file to work in, on the way to becoming an edit. */
    fun draft(context: Context): File = File.createTempFile("draft", ".tmp", dir(context))

    @Synchronized
    private fun edits(context: Context): List<Edit> = all ?: dir(context).listFiles().orEmpty().let { files ->
        // Drafts from before a restart were never finished.
        files.filter { it.name.endsWith(".tmp") }.forEach { it.delete() }
        files.filter { it.name.endsWith(".json") }.mapNotNull { f ->
            runCatching {
                val j = JSONObject(f.readText())
                val id = f.name.removeSuffix(".json")
                Edit(id, j.getString("path"), j.optString("name").ifEmpty { null }, j.optString("rev").ifEmpty { null },
                    j.getLong("created"), File(f.parentFile, "$id.data")).takeIf { it.data.exists() }
            }.getOrNull()
        }.sortedBy { it.created }
    }.also(::update)

    private fun update(list: List<Edit>) {
        all = list
        waiting.value = list.map { it.title }
    }

    @Synchronized
    private fun put(context: Context, edit: Edit) {
        val part = File(dir(context), "${edit.id}.part")
        part.writeText(edit.json().toString())
        part.renameTo(File(dir(context), "${edit.id}.json"))
        update(edits(context).filter { it.id != edit.id } + edit)
    }

    @Synchronized
    private fun remove(context: Context, edit: Edit) {
        File(dir(context), "${edit.id}.json").delete()
        edit.data.delete()
        update(edits(context).filter { it.id != edit.id })
    }

    /** The newest version of a file that the Mac doesn't have yet. */
    fun pending(context: Context, path: String): Edit? = edits(context).lastOrNull { it.name == null && it.path == path }

    /** What the file will be once everything is on the Mac. */
    fun latest(file: MacFile): MacFile {
        val edit = all?.lastOrNull { it.name == null && it.path == file.path } ?: return file
        return MacFile(JSONObject().put("path", file.path).put("name", file.name).put("kind", "file").put("write", file.writable)
            .put("rev", file.rev).put("size", edit.data.length()).put("modified", edit.created))
    }

    /** [draft] is the file's new contents. */
    fun edited(context: Context, path: String, rev: String?, draft: File) = queue(context, path, null, rev, draft)

    /** A new file for a folder on the Mac. */
    fun add(context: Context, folder: String, name: String, input: InputStream) {
        val draft = draft(context)
        try { draft.outputStream().use { input.copyTo(it) } } catch (e: Exception) { draft.delete(); throw e }
        queue(context, folder, name, null, draft)
    }

    private fun queue(context: Context, path: String, name: String?, rev: String?, draft: File) {
        val app = context.applicationContext
        edits(app)
        val id = UUID.randomUUID().toString()
        val data = File(dir(app), "$id.data")
        if (!draft.renameTo(data)) throw java.io.IOException("Couldn't save it on the phone")
        synchronized(this) {
            var base = rev
            while (base != null) base = became[path to base] ?: break
            put(app, Edit(id, path, name, base, System.currentTimeMillis(), data))
        }
        send(app)
    }

    /** Also called each time the Mac connects. */
    fun send(context: Context) {
        val app = context.applicationContext
        sender.execute {
            runCatching { for (edit in edits(app)) if (!send(app, edit.id)) break }.onFailure { Log.w("Link", "Edits have to wait: $it") }
        }
    }

    /** False when it's no use to go on with the next one. */
    private fun send(context: Context, id: String): Boolean {
        // Looked up again: saving an earlier version changes what the next one is based on.
        val edit = edits(context).firstOrNull { it.id == id } ?: return true
        try {
            val saved = edit.data.inputStream().use { MacFiles.save(context, edit.path, edit.name, edit.rev, it) }
            if (edit.name == null && !saved.conflict) rebase(context, edit, saved.file.rev)
            remove(context, edit)
            arrived.value++
            MacDocuments.changed(context, MacFile.parent(saved.file.path))
            if (saved.conflict) tell(context, edit, "${edit.title} also changed on your Mac",
                "Both are kept. Your version is ${saved.file.name}, in the same folder.")
        } catch (e: MacFileException) {
            Log.i("Link", "Not on the Mac yet: ${edit.title}: ${e.code}")
            when (e.code) {
                MacFileException.AWAY, "incomplete", "old", "unpaired" -> return false
                "ask", "off" -> {
                    tell(context, edit, "${edit.title} isn't on your Mac yet", "Opening files from the phone is turned off on your Mac.")
                    return false
                }
                else -> giveUp(context, edit, e.message)
            }
        } catch (e: java.io.IOException) {
            Log.w("Link", "Can't read an edit: $e")
            remove(context, edit)
        }
        return true
    }

    /** Later versions of the same file replace the one that was just saved. */
    @Synchronized
    private fun rebase(context: Context, saved: Edit, rev: String) {
        if (saved.rev != null && saved.rev != rev) became[saved.path to saved.rev] = rev
        edits(context).filter { it.name == null && it.path == saved.path && it.id != saved.id && it.rev == saved.rev }
            .forEach { put(context, Edit(it.id, it.path, null, rev, it.created, it.data)) }
        update(edits(context).sortedBy { it.created })
    }

    private fun giveUp(context: Context, edit: Edit, why: String?) {
        val target = Downloads.target(context, FileReceiver.safeName(edit.title))
        try {
            target.output.use { out -> edit.data.inputStream().use { it.copyTo(out) } }
            target.finish()
        } catch (e: Exception) { runCatching { target.abandon() }; throw e }
        remove(context, edit)
        tell(context, edit, "${edit.title} couldn't be saved on your Mac", "$why. Your version is in Download on this phone.")
    }

    /** The phone is about to forget the Mac. */
    fun giveUpAll(context: Context) {
        val app = context.applicationContext
        sender.execute { edits(app).forEach { runCatching { giveUp(app, it, "The phone was disconnected from the Mac") } } }
    }

    private fun tell(context: Context, edit: Edit, title: String, text: String) {
        val nm = context.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(CHANNEL, "Your Mac's files", NotificationManager.IMPORTANCE_DEFAULT))
        runCatching {
            nm.notify("mac-edit", edit.path.hashCode(), NotificationCompat.Builder(context, CHANNEL)
                .setSmallIcon(R.drawable.ic_link).setContentTitle(title).setContentText(text)
                .setStyle(NotificationCompat.BigTextStyle().bigText(text)).setAutoCancel(true)
                .setContentIntent(PendingIntent.getActivity(context, 3, Intent(context, MacFilesActivity::class.java),
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
                .build())
        }
    }
}
