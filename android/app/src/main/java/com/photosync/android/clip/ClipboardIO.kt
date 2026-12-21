package com.photosync.android.clip

import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.net.Uri
import androidx.core.content.FileProvider
import java.io.File
import java.util.UUID

/** Reads and writes this phone's clipboard. */
object ClipboardIO {
    /** Marks clips that came from the Mac, so they aren't sent back. */
    private const val LABEL = "From your Mac"
    const val MAX_PICTURE = 20 * 1024 * 1024
    private const val MAX_TEXT = 4 * 1024 * 1024

    /** What's on the clipboard, before the slow part of loading a picture. */
    class Pending(val time: Long, private val text: String?, private val picture: Uri?, private val mime: String) {
        /** Loads it; call this off the main thread. Null when it's empty or too big. */
        fun load(context: Context): Clip? {
            val now = System.currentTimeMillis()
            if (text != null) {
                val data = text.toByteArray()
                return if (data.size > MAX_TEXT) null else Clip(UUID.randomUUID().toString(), Clip.TEXT, "text/plain", data, now)
            }
            val uri = picture ?: return null
            val data = context.contentResolver.openInputStream(uri)?.use { input ->
                val out = java.io.ByteArrayOutputStream()
                val buffer = ByteArray(64 * 1024)
                while (true) {
                    val n = input.read(buffer)
                    if (n < 0) break
                    out.write(buffer, 0, n)
                    if (out.size() > MAX_PICTURE) return null
                }
                out.toByteArray()
            } ?: return null
            return Clip(UUID.randomUUID().toString(), Clip.IMAGE, mime, data, now)
        }
    }

    /**
     * Android only allows this while a window of ours has the focus. With [automatic] set,
     * returns null for clips that came from the Mac, were handled before, or are marked
     * as sensitive (passwords).
     */
    fun read(context: Context, automatic: Boolean): Pending? {
        val cm = context.getSystemService(ClipboardManager::class.java)
        val clip = cm.primaryClip ?: return null
        val description = clip.description
        if (automatic) {
            if (description.label == LABEL) return null
            if (description.timestamp == ClipPrefs(context).lastClipTime) return null
            // The key works on every version; the constant only exists since Android 13.
            if (description.extras?.getBoolean("android.content.extra.IS_SENSITIVE") == true) return null
        }
        if (clip.itemCount == 0) return null
        val item = clip.getItemAt(0)
        val uri = item.uri
        val mime = uri?.let { context.contentResolver.getType(it) } ?: ""
        if (uri != null && mime.startsWith("image/")) return Pending(description.timestamp, null, uri, mime)
        val text = item.text?.toString() ?: uri?.takeIf { it.scheme?.startsWith("http") == true }?.toString()
        return if (text.isNullOrEmpty()) null else Pending(description.timestamp, text, null, "text/plain")
    }

    /** Android allows this from the background. */
    fun write(context: Context, clip: Clip) {
        val cm = context.getSystemService(ClipboardManager::class.java)
        if (clip.isText) {
            cm.setPrimaryClip(ClipData.newPlainText(LABEL, clip.data.decodeToString()))
            return
        }
        val extension = when (clip.mime) { "image/jpeg" -> "jpg"; "image/gif" -> "gif"; "image/webp" -> "webp"; else -> "png" }
        val folder = File(context.cacheDir, "clips").apply { mkdirs() }
        val file = File(folder, "clip-${System.currentTimeMillis()}.$extension")
        file.writeBytes(clip.data)
        // Only the newest picture can still be pasted.
        folder.listFiles()?.filter { it != file }?.forEach { it.delete() }
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.files", file)
        cm.setPrimaryClip(ClipData(ClipDescription(LABEL, arrayOf(clip.mime)), ClipData.Item(uri)))
    }
}
