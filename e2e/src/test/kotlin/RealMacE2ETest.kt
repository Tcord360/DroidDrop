import com.photosync.android.MacClient
import com.photosync.android.UnauthorizedException
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.atomic.AtomicInteger

/**
 * Full protocol run, exactly as the phone does it. Point it at a server with
 * PHOTOSYNC_E2E_HOST / PHOTOSYNC_E2E_PORT / PHOTOSYNC_E2E_CODE.
 */
class RealMacE2ETest {
    private val host = System.getenv("PHOTOSYNC_E2E_HOST")
    private val port = System.getenv("PHOTOSYNC_E2E_PORT")?.toInt() ?: 8765
    private val code = System.getenv("PHOTOSYNC_E2E_CODE") ?: "123456"
    private val run = System.currentTimeMillis()

    private fun png(seed: Int): ByteArray {
        // A real, valid 1x1 PNG with a varying colour, so every file differs.
        fun crc(b: ByteArray): Int { val c = java.util.zip.CRC32(); c.update(b); return c.value.toInt() }
        fun chunk(type: String, data: ByteArray): ByteArray {
            val t = type.toByteArray()
            val buf = java.nio.ByteBuffer.allocate(12 + data.size)
            buf.putInt(data.size); buf.put(t); buf.put(data); buf.putInt(crc(t + data))
            return buf.array()
        }
        val ihdr = java.nio.ByteBuffer.allocate(13).putInt(1).putInt(1).put(8).put(2).put(0).put(0).put(0).array()
        val raw = byteArrayOf(0, (seed * 37).toByte(), (seed * 91).toByte(), (run % 251).toByte())
        val idat = java.util.zip.Deflater().run { setInput(raw); finish(); val o = ByteArray(64); val n = deflate(o); o.copyOf(n) }
        return byteArrayOf(-119, 80, 78, 71, 13, 10, 26, 10) + chunk("IHDR", ihdr) + chunk("IDAT", idat) + chunk("IEND", ByteArray(0))
    }

    @Test fun phoneAndMacTalk() {
        assumeTrue("Set PHOTOSYNC_E2E_HOST to run", host != null)
        val anon = MacClient(host!!, port)

        // Discovery check
        val info = anon.pingInfo()
        println("Mac says: name='${info.name}', wake every ${info.wakeIntervalMinutes} min")
        assertTrue(info.name.isNotBlank())

        // Pairing: wrong code refused, right code accepted
        assertThrows(Exception::class.java) { anon.pair("000001", "E2E Phone") }
        val pair = anon.pair(code, "E2E Phone $run")
        val phone = MacClient(host, port, pair.token)
        println("Paired; Mac reports ${pair.previous.size} earlier phone record(s)")

        // What's missing, then send two photos
        val keys = (1..3).map { "DCIM/Camera/E2E_${run}_$it.png|${png(it).size}" }
        assertEquals(keys.toSet(), phone.missing(keys))
        for (i in 0..1) {
            val bytes = png(i + 1)
            phone.upload(keys[i], "E2E_${run}_${i + 1}.png", "image/png", run, bytes.size.toLong(), bytes.inputStream()) {}
        }
        assertEquals(setOf(keys[2]), phone.missing(keys))

        // Sending the same photo again changes nothing
        png(1).let { phone.upload(keys[0], "E2E_${run}_1.png", "image/png", run, it.size.toLong(), it.inputStream()) {} }
        assertEquals(setOf(keys[2]), phone.missing(keys))

        // Two overlapping syncs sending the same photo at once: it must arrive exactly once
        val start = CountDownLatch(1)
        val ok = AtomicInteger()
        val threads = (1..2).map {
            Thread {
                start.await()
                val b = png(3)
                runCatching { phone.upload(keys[2], "E2E_${run}_3.png", "image/png", run, b.size.toLong(), b.inputStream()) {} }
                    .onSuccess { ok.incrementAndGet() }
            }.apply { start() }
        }
        start.countDown(); threads.forEach { it.join() }
        assertEquals(2, ok.get())
        assertTrue(phone.missing(keys).isEmpty())

        // Strangers are refused
        assertThrows(UnauthorizedException::class.java) { MacClient(host, port, "not-a-token").missing(keys) }

        // Settings backup, "reinstall", pair again, restore
        phone.saveSettings(JSONObject().put("cameraOnly", true).put("cutoffMs", 1234L))
        val again = anon.pair(code, "E2E Phone $run")
        val previous = again.previous.firstOrNull { it.name == "E2E Phone $run" }
        assertNotNull("Mac should offer the earlier record for restore", previous)
        assertTrue(previous!!.hasSettings)
        val reinstalled = MacClient(host, port, again.token)
        val restored = reinstalled.restore(previous.id)
        assertTrue(restored.getBoolean("cameraOnly"))
        assertEquals(1234L, restored.getLong("cutoffMs"))
        assertTrue("Nothing should be sent twice after a restore", reinstalled.missing(keys).isEmpty())

        // The old token no longer works; "done" is accepted
        assertThrows(UnauthorizedException::class.java) { phone.missing(keys) }
        reinstalled.done()
        println("E2E OK: 3 photos delivered once each, restore and dedupe work")
    }
}
