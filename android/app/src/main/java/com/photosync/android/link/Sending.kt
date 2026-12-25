package com.photosync.android.link

import kotlinx.coroutines.flow.MutableStateFlow
import java.util.Locale
import kotlin.math.ceil

/** How far the files on their way to the Mac are, together. [speed] is in bytes per second, 0 while it isn't known yet. */
data class SendProgress(val name: String, val number: Int, val count: Int, val sent: Long, val total: Long, val speed: Double) {
    val percent: Int get() = if (total > 0) (sent * 100 / total).toInt().coerceIn(0, 100) else 100

    val title: String get() = if (count == 1) "Sending $name" else "Sending file $number of $count"

    /** "12 MB of 40 MB · 8 seconds left" */
    val detail: String get() {
        val left = if (sent >= total) "almost done" else SendTime.left(total - sent, speed)?.let { "$it left" }
        return listOfNotNull("${SendTime.size(sent)} of ${SendTime.size(total)}", left).joinToString(" · ")
    }
}

/** Sizes and times as text. */
object SendTime {
    /** How long [bytes] take at [speed] bytes per second, or null when that isn't known. */
    fun left(bytes: Long, speed: Double): String? = if (speed <= 0) null else text(ceil(bytes / speed).toLong())

    /** Rounded, so it doesn't change all the time: "a few seconds", "25 seconds", "3 minutes", "1 hour 20 minutes" */
    fun text(seconds: Long): String {
        val minutes = (seconds + 30) / 60
        return when {
            seconds <= 5 -> "a few seconds"
            seconds <= 55 -> "${(seconds + 4) / 5 * 5} seconds"
            minutes < 60 -> many(maxOf(minutes, 1), "minute")
            minutes % 60 == 0L -> many(minutes / 60, "hour")
            else -> "${many(minutes / 60, "hour")} ${many(minutes % 60, "minute")}"
        }
    }

    private fun many(n: Long, what: String) = if (n == 1L) "1 $what" else "$n ${what}s"

    /** "840 KB", "3.2 MB", "40 MB", "1.5 GB" */
    fun size(bytes: Long): String = when {
        bytes < 1_000 -> "$bytes bytes"
        bytes < 999_500 -> "${(bytes + 500) / 1_000} KB"
        bytes < 9_950_000 -> "${number(bytes / 1e6)} MB"
        bytes < 999_500_000 -> "${(bytes + 500_000) / 1_000_000} MB"
        else -> "${number(bytes / 1e9)} GB"
    }

    private fun number(n: Double) = String.format(Locale.US, "%.1f", n).removeSuffix(".0")
}

/** Counts what's on its way: files that are added while others are being sent join them. */
class SendCount(private val clock: () -> Long = System::currentTimeMillis) {
    private class Part(val name: String, val size: Long) { var sent = 0L; var done = false }

    private val parts = LinkedHashMap<String, Part>()
    private var current: String? = null
    /** Everything that went out, also of files that started over. Only goes up. */
    private var moved = 0L
    /** When how much had gone out, of the last [WINDOW] ms. */
    private val samples = ArrayDeque<Pair<Long, Long>>()

    @Synchronized fun add(id: String, name: String, size: Long) { parts.getOrPut(id) { Part(name, size) } }

    @Synchronized fun moved(id: String, sent: Long) {
        val part = parts[id] ?: return
        current = id
        moved += maxOf(sent - part.sent, 0)
        part.sent = sent
        val now = clock()
        if (samples.isEmpty() || now - samples.last().first >= 100) samples.addLast(now to moved)
        while (samples.size > 2 && now - samples.first().first > WINDOW) samples.removeFirst()
    }

    /** The Mac has it, or refused it. */
    @Synchronized fun done(id: String) {
        parts[id]?.let { it.done = true; it.sent = it.size }
        if (parts.values.all { it.done }) clear()
    }

    /** It isn't sent after all. */
    @Synchronized fun drop(id: String) {
        parts.remove(id)
        if (parts.values.all { it.done }) clear()
    }

    @Synchronized fun clear() { parts.clear(); samples.clear(); current = null; moved = 0 }

    @Synchronized fun progress(): SendProgress? {
        if (parts.isEmpty()) return null
        val id = current?.takeIf { it in parts } ?: parts.entries.first { !it.value.done }.key
        val time = if (samples.size < 2) 0 else samples.last().first - samples.first().first
        val speed = if (time < 500) 0.0 else (samples.last().second - samples.first().second) * 1000.0 / time
        return SendProgress(parts.getValue(id).name, parts.keys.indexOf(id) + 1, parts.size,
            parts.values.sumOf { it.sent }, parts.values.sumOf { it.size }, speed)
    }

    private companion object { const val WINDOW = 5_000L }
}

/** The files on their way to the Mac right now, for the notification and the app. */
object Sending {
    val progress = MutableStateFlow<SendProgress?>(null)
    private val count = SendCount()

    fun add(items: List<Outbox.Item>) = change { items.forEach { count.add(it.id, it.name, it.size) } }
    fun moved(id: String, sent: Long) = change { count.moved(id, sent) }
    fun done(id: String) = change { count.done(id) }
    fun drop(id: String) = change { count.drop(id) }
    fun clear() = change { count.clear() }

    @Synchronized private fun change(what: () -> Unit) { what(); progress.value = count.progress() }
}
