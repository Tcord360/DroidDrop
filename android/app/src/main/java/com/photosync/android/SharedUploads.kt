package com.photosync.android

import android.content.Context
import android.net.Uri
import android.provider.MediaStore
import android.provider.OpenableColumns
import androidx.work.*
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.UUID
import java.util.concurrent.TimeUnit

/** Photos shared to DroidDrop while only photo sync is set up: copied into the app, then sent by [SyncWorker]. */
object SharedUploads {
    const val TAG = "shared"

    private fun dir(context: Context) = File(context.filesDir, "shared").apply { mkdirs() }

    /** Copies the shared items and queues their upload. Returns how many were queued. */
    fun enqueue(context: Context, uris: List<Uri>): Int {
        val resolver = context.contentResolver
        val items = JSONArray()
        for (uri in uris) {
            runCatching {
                var name = "shared_${System.currentTimeMillis()}"
                var size = -1L
                resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { c ->
                    if (c.moveToFirst()) {
                        c.getString(0)?.let { name = it }
                        if (!c.isNull(1)) size = c.getLong(1)
                    }
                }
                // Photos from the phone's own library: use the same key as a normal sync,
                // so the Mac recognises them (and never stores them twice).
                var relPath: String? = null
                var taken = 0L
                runCatching {
                    resolver.query(uri, arrayOf(MediaStore.MediaColumns.RELATIVE_PATH, MediaStore.MediaColumns.DATE_TAKEN),
                        null, null, null)?.use { c ->
                        if (c.moveToFirst()) { relPath = c.getString(0); taken = c.getLong(1) }
                    }
                }
                val mime = resolver.getType(uri) ?: "application/octet-stream"
                val copy = File(dir(context), "${UUID.randomUUID()}_${name.replace('/', '_')}")
                resolver.openInputStream(uri)!!.use { input -> copy.outputStream().use { input.copyTo(it) } }
                if (size < 0) size = copy.length()
                val key = relPath?.let { "${it.trimEnd('/')}/$name|$size" } ?: "Shared/$name|${copy.length()}"
                items.put(JSONObject()
                    .put("file", copy.path).put("key", key).put("name", name).put("mime", mime)
                    .put("taken", if (taken > 0) taken else System.currentTimeMillis()))
            }
        }
        if (items.length() == 0) return 0

        val manifest = File(dir(context), "batch-${UUID.randomUUID()}.json").apply { writeText(items.toString()) }
        val prefs = Prefs(context)
        val req = OneTimeWorkRequestBuilder<SyncWorker>()
            .setInputData(workDataOf(SyncWorker.KEY_SHARED to manifest.path))
            .setConstraints(Constraints.Builder()
                .setRequiredNetworkType(when {
                    com.photosync.android.cable.Cable.isUp -> NetworkType.NOT_REQUIRED
                    prefs.hotspotFallback -> NetworkType.NOT_REQUIRED
                    prefs.wifiOnly -> NetworkType.UNMETERED
                    else -> NetworkType.CONNECTED
                }).build())
            // Mac asleep or away: try again later (30 s, then longer).
            .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
            .addTag(TAG)
            .build()
        WorkManager.getInstance(context).enqueue(req)
        return items.length()
    }
}
