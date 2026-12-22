package com.photosync.android.link

import android.content.Context
import android.content.res.AssetFileDescriptor
import android.database.Cursor
import android.database.MatrixCursor
import android.graphics.Point
import android.net.Uri
import android.os.Bundle
import android.os.CancellationSignal
import android.os.Handler
import android.os.HandlerThread
import android.os.ParcelFileDescriptor
import android.os.ProxyFileDescriptorCallback
import android.os.storage.StorageManager
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import android.provider.DocumentsContract.Root
import android.provider.DocumentsProvider
import android.system.ErrnoException
import android.system.OsConstants
import android.util.Log
import android.webkit.MimeTypeMap
import com.photosync.android.R
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException
import java.security.MessageDigest

/**
 * The Mac as a place in Android's Files app, and wherever an app lets you choose or save a file. A document's id is its path
 * on the Mac; [TOP] holds the home folder, iCloud Drive and other disks. Only Android itself can use this, and apps only get
 * what the person picks for them.
 */
class MacDocuments : DocumentsProvider() {
    companion object {
        const val TOP = "mac"
        private const val TAG = "Link"

        private fun authority(context: Context) = "${context.packageName}.mac"
        fun uri(context: Context, file: MacFile): Uri = DocumentsContract.buildDocumentUri(authority(context), file.path)

        /** The Mac was paired, unpaired, or allows something else now. */
        fun rootsChanged(context: Context) =
            context.contentResolver.notifyChange(DocumentsContract.buildRootsUri(authority(context)), null)

        fun changed(context: Context, folder: String) =
            context.contentResolver.notifyChange(DocumentsContract.buildChildDocumentsUri(authority(context), folder.ifEmpty { TOP }), null)

        private val ROOT = arrayOf(Root.COLUMN_ROOT_ID, Root.COLUMN_FLAGS, Root.COLUMN_ICON, Root.COLUMN_TITLE, Root.COLUMN_SUMMARY, Root.COLUMN_DOCUMENT_ID)
        private val DOCUMENT = arrayOf(Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME, Document.COLUMN_MIME_TYPE,
            Document.COLUMN_FLAGS, Document.COLUMN_SIZE, Document.COLUMN_LAST_MODIFIED)
    }

    private val app get() = requireNotNull(context)
    /** Files that are being written: waits for apps to close them. */
    private val closing by lazy { Handler(HandlerThread("mac-files").apply { start() }.looper) }

    override fun onCreate() = true

    /** Android wants to hear about a missing file as this. */
    private fun <T> trying(what: () -> T): T = try { what() } catch (e: FileNotFoundException) { throw e } catch (e: IOException) {
        throw FileNotFoundException(e.message).apply { initCause(e) }
    }

    override fun queryRoots(projection: Array<out String>?): Cursor {
        val cursor = MatrixCursor(projection ?: ROOT)
        val prefs = LinkPrefs(app)
        if (prefs.isPaired && prefs.enabled && MacInfo.parse(prefs.macInfo)?.files in listOf("on", "ask")) cursor.newRow()
            .add(Root.COLUMN_ROOT_ID, TOP).add(Root.COLUMN_DOCUMENT_ID, TOP)
            .add(Root.COLUMN_TITLE, prefs.macName).add(Root.COLUMN_SUMMARY, "Your Mac's files")
            .add(Root.COLUMN_ICON, R.mipmap.ic_launcher)
            .add(Root.COLUMN_FLAGS, Root.FLAG_SUPPORTS_CREATE or Root.FLAG_SUPPORTS_IS_CHILD)
        cursor.setNotificationUri(app.contentResolver, DocumentsContract.buildRootsUri(authority(app)))
        return cursor
    }

    private class Listing(columns: Array<out String>) : MatrixCursor(columns) {
        var error: String? = null
        override fun getExtras() = Bundle().apply { error?.let { putString(DocumentsContract.EXTRA_ERROR, it) } }
    }

    override fun queryDocument(id: String, projection: Array<out String>?): Cursor = trying {
        MatrixCursor(projection ?: DOCUMENT).apply {
            if (id == TOP) newRow().add(Document.COLUMN_DOCUMENT_ID, TOP).add(Document.COLUMN_DISPLAY_NAME, LinkPrefs(app).macName)
                .add(Document.COLUMN_MIME_TYPE, Document.MIME_TYPE_DIR).add(Document.COLUMN_FLAGS, 0)
            else add(MacFiles.stat(app, id))
        }
    }

    override fun queryChildDocuments(parent: String, projection: Array<out String>?, sortOrder: String?): Cursor {
        val cursor = Listing(projection ?: DOCUMENT)
        cursor.setNotificationUri(app.contentResolver, DocumentsContract.buildChildDocumentsUri(authority(app), parent))
        try {
            val all = if (parent == TOP) MacFiles.roots(app) else MacFiles.list(app, parent)
            // Apps and photo libraries can't be opened here, and Android would show them as damaged files.
            all.filter { it.kind != MacFile.Kind.PACKAGE }.forEach { cursor.add(it) }
        } catch (e: MacFileException) {
            if (e.code == "ask") LinkService.askForFiles()
            cursor.error = e.message
        }
        return cursor
    }

    private fun MatrixCursor.add(f: MacFile) {
        var flags = 0
        if (f.isFolder && f.writable) flags = flags or Document.FLAG_DIR_SUPPORTS_CREATE
        if (f.isFile && f.writable) flags = flags or Document.FLAG_SUPPORTS_WRITE
        if ('/' in f.path && f.writable) flags = flags or Document.FLAG_SUPPORTS_DELETE or Document.FLAG_SUPPORTS_RENAME or Document.FLAG_SUPPORTS_MOVE
        if (f.hasPicture) flags = flags or Document.FLAG_SUPPORTS_THUMBNAIL
        newRow().add(Document.COLUMN_DOCUMENT_ID, f.path).add(Document.COLUMN_DISPLAY_NAME, f.name)
            .add(Document.COLUMN_MIME_TYPE, if (f.isFolder) Document.MIME_TYPE_DIR else f.mime)
            .add(Document.COLUMN_FLAGS, flags)
            .add(Document.COLUMN_SIZE, if (f.isFile) f.size else null)
            .add(Document.COLUMN_LAST_MODIFIED, f.modified.takeIf { it > 0 })
    }

    override fun getDocumentType(id: String): String = if (id == TOP) Document.MIME_TYPE_DIR else trying {
        MacFiles.stat(app, id).let { if (it.isFolder) Document.MIME_TYPE_DIR else it.mime }
    }

    /** The Mac refuses paths with ".." in them, so the beginning says enough. */
    override fun isChildDocument(parent: String, id: String) = parent == TOP || id.startsWith("$parent/")

    // ---- Changing ----

    override fun createDocument(parent: String, mimeType: String, displayName: String): String = trying {
        val made = if (mimeType == Document.MIME_TYPE_DIR) MacFiles.makeFolder(app, parent, displayName) else {
            // Android leaves it to us to give "Notes" of the type text/plain its .txt.
            val ending = MimeTypeMap.getSingleton().getExtensionFromMimeType(mimeType)
            val name = if (ending == null || '.' in displayName) displayName else "$displayName.$ending"
            MacFiles.save(app, parent, name, null, ByteArray(0).inputStream()).file
        }
        changed(app, parent)
        made.path
    }

    override fun renameDocument(id: String, displayName: String): String = trying {
        MacFiles.move(app, id, name = displayName).path.also { gone(id) }
    }

    override fun moveDocument(id: String, from: String?, to: String): String = trying {
        MacFiles.move(app, id, to = to).path.also { gone(id); changed(app, to) }
    }

    /** To the Mac's Trash, so it can be put back. */
    override fun deleteDocument(id: String) = trying { MacFiles.trash(app, id); gone(id) }

    private fun gone(id: String) {
        revokeDocumentPermission(id)
        changed(app, MacFile.parent(id))
    }

    // ---- Contents ----

    override fun openDocument(id: String, mode: String, signal: CancellationSignal?): ParcelFileDescriptor = trying {
        val pending = MacEdits.pending(app, id)
        if ('w' in mode) return@trying write(id, mode, pending)
        if (pending != null) return@trying ParcelFileDescriptor.open(pending.data, ParcelFileDescriptor.MODE_READ_ONLY)
        val file = MacFiles.stat(app, id)
        if (!file.isFile) throw FileNotFoundException("Not a file")
        read(file)
    }

    /** Pieces come from the Mac as the app reads them, so a long video starts at once. */
    private fun read(file: MacFile): ParcelFileDescriptor {
        val reader = MacFiles.Reader(app, file)
        val thread = HandlerThread("mac-file").apply { start() }
        val callback = object : ProxyFileDescriptorCallback() {
            override fun onGetSize() = file.size
            override fun onRead(offset: Long, size: Int, data: ByteArray): Int = try { reader.read(offset, data, size) } catch (e: IOException) {
                Log.i(TAG, "Reading stopped: $e")
                throw ErrnoException("read", OsConstants.EIO)
            }
            override fun onRelease() { reader.close(); thread.quitSafely() }
        }
        return try {
            app.getSystemService(StorageManager::class.java).openProxyFileDescriptor(ParcelFileDescriptor.MODE_READ_ONLY, callback, Handler(thread.looper))
        } catch (e: IOException) { reader.close(); thread.quitSafely(); throw e }
    }

    /**
     * The app writes to a copy on the phone. Only when it's done, and didn't crash halfway, does the copy go to the Mac,
     * which puts it in the place of the original in one step.
     */
    private fun write(id: String, mode: String, pending: MacEdits.Edit?): ParcelFileDescriptor {
        val file = MacFiles.stat(app, id)
        if (!file.isFile || !file.writable) throw FileNotFoundException("This file can't be changed")
        val rev = if (pending != null) pending.rev else file.rev
        val draft = MacEdits.draft(app)
        try {
            val flags = ParcelFileDescriptor.parseMode(mode)
            var before: String? = null
            if (flags and ParcelFileDescriptor.MODE_TRUNCATE == 0) {
                draft.outputStream().use { out -> if (pending != null) pending.data.inputStream().use { it.copyTo(out) } else MacFiles.download(app, file, out) }
                before = sum(draft)
            }
            return ParcelFileDescriptor.open(draft, flags, closing) { problem ->
                when (problem) {
                    null -> finish(id, rev, draft, before)
                    // The app went on in a way that hides whether it succeeds. Wait until it's quiet, and keep the original too.
                    is ParcelFileDescriptor.FileDescriptorDetachedException -> whenQuiet(draft, -1) { finish(id, null, draft, before) }
                    else -> { Log.i(TAG, "An edit was interrupted: $problem"); draft.delete() }
                }
            }
        } catch (e: Exception) { draft.delete(); throw e }
    }

    private fun finish(id: String, rev: String?, draft: File, before: String?) {
        if (before != null && sum(draft) == before) { draft.delete(); return } // only opened, not changed
        runCatching { MacEdits.edited(app, id, rev, draft) }.onFailure { Log.w(TAG, "An edit got lost: $it") }
        changed(app, MacFile.parent(id))
    }

    private fun whenQuiet(draft: File, seen: Long, then: () -> Unit) {
        val now = draft.lastModified() xor (draft.length() shl 20)
        if (now == seen) then() else closing.postDelayed({ whenQuiet(draft, now, then) }, 10_000)
    }

    private fun sum(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buffer = ByteArray(128 * 1024)
            while (true) { val n = input.read(buffer); if (n < 0) break; digest.update(buffer, 0, n) }
        }
        return MacFiles.hex(digest.digest())
    }

    override fun openDocumentThumbnail(id: String, size: Point, signal: CancellationSignal?): AssetFileDescriptor = trying {
        val picture = MacFiles.thumbnail(app, id, maxOf(size.x, size.y).coerceIn(96, 1024))
        val file = File.createTempFile("thumb", ".jpg", app.cacheDir)
        try {
            file.writeBytes(picture)
            AssetFileDescriptor(ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY), 0, picture.size.toLong())
        } finally { file.delete() } // stays readable while it's open
    }
}
