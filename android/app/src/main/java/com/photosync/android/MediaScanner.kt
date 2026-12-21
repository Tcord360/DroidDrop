package com.photosync.android

import android.content.ContentUris
import android.content.Context
import android.net.Uri
import android.os.Build
import android.provider.MediaStore

data class MediaItem(
    val uri: Uri,
    val key: String,
    val displayName: String,
    val mime: String,
    val size: Long,
    val dateTakenMs: Long,
    val addedMs: Long = 0,
    /** Set when the frame should go into a per-burst album on the Mac. */
    val burstId: String? = null,
)

/** Reads the phone's photo and video library from MediaStore. */
class MediaScanner(private val context: Context) {
    /** Burst frames held back by the last scan because the burst was still being taken. */
    var lastBurstsWaiting = 0
        private set


    fun scan(includeVideos: Boolean, cameraOnly: Boolean, cutoffMs: Long, burstMode: BurstMode = BurstMode.ALL): List<MediaItem> {
        val items = ArrayList<MediaItem>()
        items += query(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, "image/jpeg", cameraOnly, cutoffMs)
        if (includeVideos) {
            items += query(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, "video/mp4", cameraOnly, cutoffMs)
        }
        // Oldest first, so an interrupted sync resumes in a sensible order.
        items.sortBy { it.dateTakenMs }
        lastBurstsWaiting = 0
        val r = BurstFilter.filter(items.map { BurstFilter.Frame(it.key.substringBeforeLast('/'), it.displayName, it.addedMs) },
                                   System.currentTimeMillis(), burstMode)
        lastBurstsWaiting = r.waiting
        val kept = items.filterIndexed { i, _ -> i in r.keep }
        if (burstMode != BurstMode.ALBUMS) return kept
        return kept.map { item -> BurstFilter.burstId(item.displayName)?.let { item.copy(burstId = it) } ?: item }
    }

    private fun query(collection: Uri, defaultMime: String, cameraOnly: Boolean, cutoffMs: Long): List<MediaItem> {
        val pathCol = if (Build.VERSION.SDK_INT >= 29) MediaStore.MediaColumns.RELATIVE_PATH else MediaStore.MediaColumns.DATA
        val projection = arrayOf(
            MediaStore.MediaColumns._ID,
            MediaStore.MediaColumns.DISPLAY_NAME,
            MediaStore.MediaColumns.MIME_TYPE,
            MediaStore.MediaColumns.SIZE,
            MediaStore.MediaColumns.DATE_ADDED,
            MediaStore.MediaColumns.DATE_MODIFIED,
            MediaStore.MediaColumns.DATE_TAKEN,
            pathCol,
        )
        val selection = StringBuilder("${MediaStore.MediaColumns.SIZE} > 0")
        val args = ArrayList<String>()
        if (Build.VERSION.SDK_INT >= 29) {
            selection.append(" AND ${MediaStore.MediaColumns.IS_PENDING} = 0")
            if (Build.VERSION.SDK_INT >= 30) selection.append(" AND ${MediaStore.MediaColumns.IS_TRASHED} = 0")
        }
        if (cutoffMs > 0) {
            selection.append(" AND ${MediaStore.MediaColumns.DATE_ADDED} >= ?")
            args += (cutoffMs / 1000).toString()
        }
        if (cameraOnly) {
            selection.append(" AND $pathCol LIKE ?")
            args += if (Build.VERSION.SDK_INT >= 29) "DCIM/%" else "%/DCIM/%"
        }

        val out = ArrayList<MediaItem>()
        context.contentResolver.query(collection, projection, selection.toString(), args.toTypedArray(), null)?.use { c ->
            val idCol = c.getColumnIndexOrThrow(MediaStore.MediaColumns._ID)
            val nameCol = c.getColumnIndexOrThrow(MediaStore.MediaColumns.DISPLAY_NAME)
            val mimeCol = c.getColumnIndexOrThrow(MediaStore.MediaColumns.MIME_TYPE)
            val sizeCol = c.getColumnIndexOrThrow(MediaStore.MediaColumns.SIZE)
            val addedCol = c.getColumnIndexOrThrow(MediaStore.MediaColumns.DATE_ADDED)
            val modCol = c.getColumnIndexOrThrow(MediaStore.MediaColumns.DATE_MODIFIED)
            val takenCol = c.getColumnIndexOrThrow(MediaStore.MediaColumns.DATE_TAKEN)
            val pCol = c.getColumnIndexOrThrow(pathCol)
            while (c.moveToNext()) {
                val id = c.getLong(idCol)
                val name = c.getString(nameCol) ?: "IMG_$id"
                val size = c.getLong(sizeCol)
                val path = c.getString(pCol) ?: ""
                val relPath = if (Build.VERSION.SDK_INT >= 29) path else path.substringBeforeLast('/')
                var taken = c.getLong(takenCol)
                if (taken <= 0) taken = c.getLong(modCol) * 1000
                if (taken <= 0) taken = c.getLong(addedCol) * 1000
                out += MediaItem(
                    uri = ContentUris.withAppendedId(collection, id),
                    // Folder + name + size: stable across app reinstalls, changes if the photo is edited.
                    key = "${relPath.trimEnd('/')}/$name|$size",
                    displayName = name,
                    mime = c.getString(mimeCol) ?: defaultMime,
                    size = size,
                    dateTakenMs = taken,
                    addedMs = c.getLong(addedCol) * 1000,
                )
            }
        }
        return out
    }
}
