package com.photosync.android

import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder

class UnauthorizedException : IOException("The Mac no longer recognises this phone. Pair again.")
class StoppedException : IOException("Stopped")

/** Talks to the DroidDrop Mac app over plain HTTP on the local network. */
class MacClient(private val host: String, private val port: Int, private val token: String? = null) {

    companion object {
        /** As a host: the Mac at the other end of the cable (Cable.kt). */
        const val CABLE = "cable"
        /** The port on this phone that leads there, or null without a cable, or when a token shouldn't go to that Mac. */
        @Volatile var cablePort: (hasToken: Boolean) -> Int? = { null }
        /** The port on this phone for what has to go on when the cable comes in or out (Steady.kt), or null when that can't be. */
        @Volatile var steadyPort: () -> Int? = { null }
    }

    private fun url(path: String): URL {
        if (host == CABLE) return URL("http://127.0.0.1:${cablePort(token != null) ?: steadyPort() ?: throw IOException("The cable isn't connected")}$path")
        val h = if (host.contains(':')) "[$host]" else host // IPv6 literal
        return URL("http://$h:$port$path")
    }

    private fun open(path: String, method: String, readTimeoutMs: Int = 20_000, steady: Int? = null): HttpURLConnection {
        val c = (steady?.let { URL("http://127.0.0.1:$it$path") } ?: url(path)).openConnection() as HttpURLConnection
        c.requestMethod = method
        c.connectTimeout = 5_000
        c.readTimeout = readTimeoutMs
        c.useCaches = false
        token?.let { c.setRequestProperty("X-PhotoSync-Token", it) }
        return c
    }

    private fun readJson(c: HttpURLConnection): JSONObject {
        val code = c.responseCode
        if (code == 401) throw UnauthorizedException()
        val stream = if (code in 200..299) c.inputStream else c.errorStream
        val text = stream?.bufferedReader()?.use { it.readText() } ?: ""
        if (code !in 200..299) {
            val msg = runCatching { JSONObject(text).optString("error") }.getOrNull()
            throw IOException("Mac replied $code${if (!msg.isNullOrBlank()) ": $msg" else ""}")
        }
        return if (text.isBlank()) JSONObject() else JSONObject(text)
    }

    private fun postJson(path: String, body: JSONObject): JSONObject {
        val c = open(path, "POST")
        try {
            val bytes = body.toString().toByteArray()
            c.doOutput = true
            c.setRequestProperty("Content-Type", "application/json")
            c.setFixedLengthStreamingMode(bytes.size)
            c.outputStream.use { it.write(bytes) }
            return readJson(c)
        } finally {
            c.disconnect()
        }
    }

    /** What /ping tells us: the Mac's name, and its wake timetable when it sleeps. */
    data class PingInfo(
        val name: String,
        val wakeIntervalMinutes: Int,
        val wakeWindowSeconds: Int,
        val requirePhoneCharging: Boolean,
        val phoneMinBattery: Int,
        /** Where the encrypted connection is, or null on a Mac app that doesn't have it yet. */
        val linkPort: Int?,
    )

    fun pingInfo(): PingInfo {
        val c = open("/ping", "GET")
        try {
            val j = readJson(c)
            if (j.optString("app") != "PhotoSync") throw IOException("Not a DroidDrop Mac")
            val sleep = j.optJSONObject("sleepSync")
            return PingInfo(
                j.optString("name", host),
                sleep?.optInt("intervalMinutes", 0) ?: 0,
                sleep?.optInt("windowSeconds", 0) ?: 0,
                sleep?.optBoolean("requirePhoneCharging", false) ?: false,
                sleep?.optInt("phoneMinBattery", 0) ?: 0,
                j.optInt("link", 0).takeIf { it > 0 },
            )
        } finally {
            c.disconnect()
        }
    }

    /** Returns the Mac's display name, or throws if it isn't a DroidDrop Mac. */
    fun ping(): String = pingInfo().name

    data class PreviousPhone(val id: String, val name: String, val pairedAtMs: Long, val hasSettings: Boolean)
    data class PairResult(val token: String, val macName: String, val previous: List<PreviousPhone>)

    fun pair(code: String, deviceName: String): PairResult {
        val j = postJson("/pair", JSONObject().put("code", code).put("deviceName", deviceName))
        val arr = j.optJSONArray("previous") ?: JSONArray()
        val previous = (0 until arr.length()).map {
            val p = arr.getJSONObject(it)
            PreviousPhone(p.getString("id"), p.optString("name"), p.optLong("pairedAt"), p.optBoolean("hasSettings"))
        }
        return PairResult(j.getString("token"), j.optString("name", host), previous)
    }

    /** Tells a sleeping Mac this phone is finished, so it can go back to sleep. */
    fun done() {
        postJson("/done", JSONObject())
    }

    class TooOldException : IOException("The Mac app is too old")

    /** Asks the Mac to let this phone pair for the encrypted connection. Returns the port for it. */
    fun openLink(phoneId: String): Int {
        if (pingInfo().linkPort == null) throw TooOldException()
        return postJson("/link", JSONObject().put("id", phoneId)).getInt("port")
    }

    /** Stores this phone's options on the Mac, so a reinstall can get them back. */
    fun saveSettings(settings: JSONObject) {
        postJson("/settings", settings)
    }

    /** Takes over an earlier install's settings and sync history. Returns its settings. */
    fun restore(fromDeviceId: String): JSONObject =
        postJson("/restore", JSONObject().put("fromDeviceId", fromDeviceId)).optJSONObject("settings") ?: JSONObject()

    /** Sends a batch of keys; returns the ones the Mac doesn't have yet. */
    fun missing(keys: List<String>): Set<String> {
        val j = postJson("/check", JSONObject().put("keys", JSONArray(keys)))
        val arr = j.getJSONArray("missing")
        return (0 until arr.length()).map { arr.getString(it) }.toHashSet()
    }

    fun upload(
        key: String,
        fileName: String,
        mime: String,
        dateTakenMs: Long,
        length: Long,
        input: InputStream,
        shouldStop: () -> Boolean = { false },
        burstId: String? = null,
        /** Goes on when the cable comes in or out. The Mac can be too old for that. */
        steady: Boolean = true,
        onBytes: (Long) -> Unit,
    ) {
        val c = open("/upload", "PUT", readTimeoutMs = 180_000, steady = if (steady && token != null) steadyPort() else null)
        try {
            c.doOutput = true
            c.setFixedLengthStreamingMode(length)
            c.setRequestProperty("Content-Type", "application/octet-stream")
            c.setRequestProperty("X-Key", enc(key))
            c.setRequestProperty("X-Filename", enc(fileName))
            c.setRequestProperty("X-Mime", mime)
            c.setRequestProperty("X-Date-Taken", dateTakenMs.toString())
            burstId?.let { c.setRequestProperty("X-Burst-Id", enc(it)) } // Mac puts it in a per-burst album
            c.outputStream.use { out ->
                val buf = ByteArray(256 * 1024)
                var sent = 0L
                while (sent < length) {
                    if (shouldStop()) throw StoppedException()
                    val n = input.read(buf, 0, minOf(buf.size.toLong(), length - sent).toInt())
                    if (n < 0) throw IOException("File ended early: $fileName")
                    out.write(buf, 0, n)
                    sent += n
                    onBytes(n.toLong())
                }
            }
            readJson(c)
        } finally {
            c.disconnect()
        }
    }

    private fun enc(s: String) = URLEncoder.encode(s, "UTF-8").replace("+", "%20")
}
