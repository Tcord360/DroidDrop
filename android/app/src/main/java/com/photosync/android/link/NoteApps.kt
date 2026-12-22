package com.photosync.android.link

import android.content.Context
import android.content.Intent
import android.content.pm.verify.domain.DomainVerificationManager
import android.content.pm.verify.domain.DomainVerificationUserState
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.drawable.AdaptiveIconDrawable
import android.os.Build
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.text.Collator
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap

/** Which apps' notifications go to the Mac: [standard] for all of them, also ones installed later, except [exceptions]. */
data class NoteChoice(val standard: Boolean, val exceptions: Set<String>) {
    fun sends(pkg: String) = standard != (pkg in exceptions)
    fun with(pkg: String, on: Boolean) = copy(exceptions = if (on == standard) exceptions - pkg else exceptions + pkg)

    fun summary() = when {
        exceptions.isEmpty() -> if (standard) "All apps" else "No apps"
        standard -> "All except ${exceptions.size}"
        exceptions.size == 1 -> "1 app"
        else -> "${exceptions.size} apps"
    }

    companion object {
        fun all(on: Boolean) = NoteChoice(on, emptySet())
    }
}

data class NoteApp(val pkg: String, val name: String)

/** The apps to choose from: those with an icon, and any other that sent something. */
object NoteApps {
    private val names = ConcurrentHashMap<String, String>()

    /** The Mac and the person here can both change it. */
    @Synchronized fun change(context: Context, change: (NoteChoice) -> NoteChoice): NoteChoice {
        val prefs = LinkPrefs(context)
        return change(prefs.noteChoice).also { prefs.noteChoice = it }
    }

    /** An app sent a notification. */
    @Synchronized fun sent(context: Context, pkg: String) {
        val prefs = LinkPrefs(context)
        val known = prefs.noteSenders
        if (pkg !in known) prefs.noteSenders = known + pkg
    }

    /** Takes a moment the first time. */
    fun list(context: Context): List<NoteApp> {
        val pm = context.packageManager
        val open = pm.queryIntentActivities(Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER), 0).map { it.activityInfo.packageName }
        val order = Collator.getInstance()
        return (open + LinkPrefs(context).noteSenders).distinct().filter { it != context.packageName }.mapNotNull { pkg ->
            val name = names[pkg] ?: runCatching { pm.getApplicationLabel(pm.getApplicationInfo(pkg, 0)).toString() }.getOrNull()?.also { names[pkg] = it }
            name?.let { NoteApp(pkg, it) } // without a name it's no longer installed
        }.sortedWith { a, b -> order.compare(a.name, b.name) }
    }

    fun message(context: Context): JSONObject {
        val choice = LinkPrefs(context).noteChoice
        val apps = JSONArray()
        list(context).forEach { apps.put(JSONObject().put("pkg", it.pkg).put("name", it.name.take(100)).put("on", choice.sends(it.pkg))) }
        return JSONObject().put("t", "apps").put("apps", apps)
    }
}

/** An app's icon for the Mac: a full square, because macOS rounds the corners its own way. */
object AppIcon {
    private const val SIZE = 512

    /** Empty when there's no such app. */
    fun png(context: Context, pkg: String): ByteArray = runCatching {
        val icon = context.packageManager.getApplicationIcon(pkg)
        val bitmap = Bitmap.createBitmap(SIZE, SIZE, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        canvas.drawColor(Color.WHITE)
        if (icon is AdaptiveIconDrawable) {
            // Its layers are half as big again as what's visible of them.
            listOfNotNull(icon.background, icon.foreground).forEach {
                it.setBounds(-SIZE / 4, -SIZE / 4, SIZE + SIZE / 4, SIZE + SIZE / 4)
                it.draw(canvas)
            }
        } else {
            icon.setBounds(SIZE / 8, SIZE / 8, SIZE - SIZE / 8, SIZE - SIZE / 8)
            icon.draw(canvas)
        }
        ByteArrayOutputStream().also { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
    }.getOrDefault(ByteArray(0))
}

/** An app's website, from the addresses the app opens itself ("app links"). */
object AppSite {
    private val found = ConcurrentHashMap<String, String>()

    fun of(context: Context, pkg: String): String? {
        if (Build.VERSION.SDK_INT < 31) return null
        return found.getOrPut(pkg) {
            runCatching {
                val hosts = context.getSystemService(DomainVerificationManager::class.java).getDomainVerificationUserState(pkg)?.hostToStateMap.orEmpty()
                pick(pkg, hosts.mapValues { it.value == DomainVerificationUserState.DOMAIN_STATE_VERIFIED }, Locale.getDefault().country)
            }.getOrNull().orEmpty()
        }.ifEmpty { null }
    }

    /** Addresses that only pass people on to an app. */
    private val passers = setOf("app.link", "page.link", "onelink.me", "sng.link", "smart.link", "adj.st", "go.link", "branch.io", "firebaseapp.com", "web.app")
    private val everyday = setOf("com", "org", "net", "android", "app", "apps", "mobile", "google", "client", "main")
    private val secondLevel = setOf("co", "com", "org", "net", "gov", "ac")

    /** The part someone registered: bbc.co.uk for www.bbc.co.uk. */
    private fun domain(host: String): String {
        val parts = host.split('.')
        val n = if (parts.size > 2 && parts.last().length == 2 && parts[parts.size - 2] in secondLevel) 3 else 2
        return parts.takeLast(n).joinToString(".")
    }

    /** [hosts] with whether Android checked that they belong to the app. Null when none is clearly its website. */
    fun pick(pkg: String, hosts: Map<String, Boolean>, country: String): String? {
        val words = pkg.lowercase().split('.', '_').filter { it.length >= 3 && it !in everyday }
        val usable = hosts.mapKeys { it.key.lowercase() }.filterKeys { '*' !in it && '.' in it && domain(it) !in passers }
        val named = usable.keys.filter { host ->
            val name = domain(host).substringBefore('.').replace("-", "")
            words.any { it == name || (name.length >= 4 && name in it) || (it.length >= 4 && it in name) }
        }
        val candidates = named.ifEmpty {
            // Another name than the app's, but then only if there's no doubt.
            usable.filterValues { it }.keys.takeIf { checked -> checked.map(::domain).distinct().size == 1 }.orEmpty()
        }
        return candidates.minWithOrNull(compareBy(
            { if (country.isNotEmpty() && it.endsWith("." + country.lowercase())) 0 else 1 },
            { when (it) { "www." + domain(it) -> 0; domain(it) -> 1; else -> 2 } },
            { it.length }, { it },
        ))
    }
}
