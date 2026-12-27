package com.photosync.android.controls

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.util.Log
import com.photosync.android.BuildConfig
import com.photosync.android.link.LinkService
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.GlobalScope
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.launch

/**
 * How Glass Center talks to DroidDrop: ContentResolver.call with "list", "tap" and "set". Exported, so
 * Android starts DroidDrop for it, but only Glass Center, signed with its own key, gets an answer.
 */
class GlassProvider : ContentProvider() {
    companion object {
        const val CALLER = "com.glasscenter.app"
        private const val CERTIFICATE = "70:68:10:30:47:53:C1:4D:5C:09:77:6F:D0:AA:F9:1B:42:D7:1C:D7:66:52:90:FD:E0:CC:3C:94:DB:C7:D3:73"
        val URI: Uri = Uri.parse("content://${BuildConfig.APPLICATION_ID}.controls")

        /** Whether [caller] may use this. Android itself makes sure the name is the caller's own. */
        fun isAllowed(context: Context, caller: String?): Boolean {
            if (caller == context.packageName) return true // our own tests
            if (caller != CALLER || Build.VERSION.SDK_INT < 28) return false
            val certificate = CERTIFICATE.split(':').map { it.toInt(16).toByte() }.toByteArray()
            return context.packageManager.hasSigningCertificate(caller, certificate, PackageManager.CERT_INPUT_SHA256)
        }
    }

    @Suppress("OPT_IN_USAGE") // it lives as long as the app's process
    override fun onCreate(): Boolean {
        val app = context!!.applicationContext
        // Glass Center also asks once a second while it's open; this is for the moment something changes.
        GlobalScope.launch(Dispatchers.Default) {
            combine(LinkService.state, LinkService.mac) { state, mac -> Triple(state.connected, state.bluetooth, mac?.locked) }
                .distinctUntilChanged()
                .collect { runCatching { app.contentResolver.notifyChange(URI, null) } }
        }
        return true
    }

    override fun call(method: String, arg: String?, extras: Bundle?): Bundle? {
        val context = context!!.applicationContext
        if (!isAllowed(context, callingPackage)) throw SecurityException("DroidDrop only answers Glass Center")
        return try {
            when (method) {
                "list" -> GlassControls.list(context, extras?.getBoolean("icons", true) ?: true)
                "tap" -> GlassControls.tap(context, arg)
                "set" -> if (extras?.containsKey("on") == true) GlassControls.tap(context, arg, extras.getBoolean("on"))
                    else GlassControls.result(false, "DroidDrop has no sliders")
                else -> null
            }?.also { if (method != "list") context.contentResolver.notifyChange(URI, null) }
        } catch (e: Exception) {
            Log.w("Glass", "$method $arg: $e")
            GlassControls.result(false, "DroidDrop couldn't do that")
        }
    }

    override fun query(uri: Uri, projection: Array<String>?, selection: String?, selectionArgs: Array<String>?, sortOrder: String?) = null
    override fun getType(uri: Uri): String? = null
    override fun insert(uri: Uri, values: ContentValues?): Uri? = null
    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<String>?) = 0
    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<String>?) = 0
}
