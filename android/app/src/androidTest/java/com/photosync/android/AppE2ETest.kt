package com.photosync.android

import android.Manifest
import android.content.ContentValues
import android.graphics.Bitmap
import android.graphics.Color
import android.provider.MediaStore
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.rule.GrantPermissionRule
import androidx.work.WorkManager
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestDispatcher
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.FixMethodOrder
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.junit.runners.MethodSorters
import java.net.URL
import kotlin.coroutines.CoroutineContext

/**
 * Tells the Compose test tool which dispatcher to use, without becoming part of the app's coroutine contexts. The
 * tool would otherwise keep [dispatcher] next to its own, and WorkManager's flows then fail with "Flow invariant is violated".
 */
private class DispatcherOnly(private val dispatcher: TestDispatcher) : CoroutineContext {
    @Volatile var taken = false
        private set

    override fun <E : CoroutineContext.Element> get(key: CoroutineContext.Key<E>): E? = dispatcher[key]?.also { taken = true }
    override fun <R> fold(initial: R, operation: (R, CoroutineContext.Element) -> R): R = initial
    override fun minusKey(key: CoroutineContext.Key<*>): CoroutineContext = this
    override fun plus(context: CoroutineContext): CoroutineContext = context
}

/**
 * Drives the real app on an emulator against the stand-in Mac (mock_mac.py) running
 * on the host computer, which the emulator reaches as 10.0.2.2.
 */
@RunWith(AndroidJUnit4::class)
@FixMethodOrder(MethodSorters.NAME_ASCENDING)
class AppE2ETest {
    private val mac = "10.0.2.2:8765"
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context = instrumentation.targetContext

    @get:Rule(order = 0)
    val permissions: GrantPermissionRule = GrantPermissionRule.grant(
        Manifest.permission.READ_MEDIA_IMAGES,
        Manifest.permission.READ_MEDIA_VIDEO,
        Manifest.permission.ACCESS_MEDIA_LOCATION,
        Manifest.permission.POST_NOTIFICATIONS,
    )

    private val onTestClock = DispatcherOnly(StandardTestDispatcher())

    @get:Rule(order = 1)
    // By default the test tool redraws the screen on whatever thread brings news, such as WorkManager's, and
    // Android then stops the test. This way it waits for the test's clock, which runs on the main thread.
    @OptIn(ExperimentalTestApi::class)
    val compose = createAndroidComposeRule<MainActivity>(effectContext = onTestClock)

    @get:Rule(order = 2)
    val onFailure = object : org.junit.rules.TestWatcher() {
        override fun failed(e: Throwable?, description: org.junit.runner.Description) {
            screenshot("FAILED-${description.methodName}")
        }
    }

    @Before fun setUp() {
        assertTrue("the test tool should use the dispatcher it's given", onTestClock.taken)
        Prefs(context).wifiOnly = false // the emulator's network may count as metered
    }

    private fun stats(): JSONObject = JSONObject(URL("http://$mac/_test/stats").readText())

    private fun screenshot(name: String) {
        compose.waitForIdle()
        Thread.sleep(500)
        instrumentation.uiAutomation.executeShellCommand("mkdir -p /data/local/tmp/screens").close()
        instrumentation.uiAutomation.executeShellCommand("screencap -p /data/local/tmp/screens/$name.png").close()
        Thread.sleep(1500)
    }

    private fun addPhotos(prefix: String, count: Int) {
        val resolver = context.contentResolver
        repeat(count) { i ->
            val values = ContentValues().apply {
                put(MediaStore.Images.Media.DISPLAY_NAME, "${prefix}_$i.jpg")
                put(MediaStore.Images.Media.MIME_TYPE, "image/jpeg")
                put(MediaStore.Images.Media.RELATIVE_PATH, "DCIM/Camera")
            }
            val uri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)!!
            val bmp = Bitmap.createBitmap(64, 48, Bitmap.Config.ARGB_8888).apply { eraseColor(Color.rgb(i * 9, 120, 200)) }
            resolver.openOutputStream(uri)!!.use { bmp.compress(Bitmap.CompressFormat.JPEG, 90, it) }
        }
    }

    private fun waitFor(what: String, timeoutMs: Long = 90_000, check: () -> Boolean) {
        val end = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < end) {
            compose.mainClock.advanceTimeByFrame() // the app's own work waits for this clock
            if (runCatching(check).getOrDefault(false)) return
            Thread.sleep(500)
        }
        throw AssertionError("Timed out waiting for: $what")
    }

    private fun pairByIp() {
        compose.waitUntil(15_000) { compose.onAllNodesWithText("Enter IP address").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText("Enter IP address").performScrollTo().performClick()
        compose.onNodeWithText("Mac IP (shown in the Mac app)").performScrollTo().performTextInput(mac)
        // Search results and the keyboard can move this button just before the tap, which then lands beside it.
        compose.waitUntil(15_000) {
            val open = compose.onAllNodesWithText("Pairing code").fetchSemanticsNodes().isNotEmpty()
            if (!open) runCatching { compose.onNodeWithText("Continue").performScrollTo().performClick() }
            open
        }
        compose.onNodeWithText("Pairing code").performTextInput("123456")
        screenshot("02-pair-dialog")
        compose.onNodeWithText("Pair").performClick()
    }

    /** While a sync runs, Stop takes the place of this button, so it can go between looking and tapping. */
    private fun tapSyncNow() = compose.waitUntil(60_000) {
        runCatching { compose.onNodeWithText("Sync now").performScrollTo().performClick() }.isSuccess
    }

    @Test fun test1_pairAndSync() {
        addPhotos("A", 8)
        screenshot("01-first-launch")
        val before = stats().getInt("uploads") // counted first: pairing already starts a sync by itself
        pairByIp()
        waitFor("8 photos to reach the Mac") { stats().getInt("uploads") - before >= 8 }
        compose.waitUntil(30_000) { compose.onAllNodesWithText("Sent", substring = true).fetchSemanticsNodes().isNotEmpty() }
        screenshot("03-synced")
        assertEquals("the phone should tell the Mac it's done", true, stats().getInt("done") >= 1)
        tapSyncNow()
        compose.waitUntil(30_000) { compose.onAllNodesWithText("Up to date", substring = true).fetchSemanticsNodes().isNotEmpty() }
    }

    @Test fun test2_reinstallRestoreSendsNothingTwice() {
        // Simulate a reinstall: the phone forgets everything.
        WorkManager.getInstance(context).cancelAllWork()
        Prefs(context).forgetMac()
        compose.activityRule.scenario.recreate()
        val before = stats()
        pairByIp()
        compose.waitUntil(15_000) { compose.onAllNodesWithText("Restore from the Mac?").fetchSemanticsNodes().isNotEmpty() }
        screenshot("04-restore")
        compose.onAllNodesWithText("Paired", substring = true)[0].performClick()
        tapSyncNow()
        compose.waitUntil(60_000) { compose.onAllNodesWithText("Up to date", substring = true).fetchSemanticsNodes().isNotEmpty() }
        assertEquals("no photo may be sent twice", before.getInt("uploads"), stats().getInt("uploads"))
        screenshot("05-up-to-date")
    }

    @Test fun test3_stopReallyStops() {
        addPhotos("B", 40) // the mock waits per upload, so this takes a while
        val before = stats().getInt("uploads")
        tapSyncNow()
        waitFor("the first upload") { stats().getInt("uploads") > before }
        compose.waitUntil(15_000) { compose.onAllNodesWithText("Stop").fetchSemanticsNodes().isNotEmpty() }
        screenshot("06-syncing")
        compose.onNodeWithText("Stop").performClick()
        compose.waitUntil(30_000) { compose.onAllNodesWithText("Stopped", substring = true).fetchSemanticsNodes().isNotEmpty() }
        val sent = stats().getInt("uploads") - before
        Thread.sleep(3_000)
        assertEquals("nothing more is sent after Stop", sent, stats().getInt("uploads") - before)
        assertTrue("Stop should end the sync early (sent $sent of 40)", sent < 40)
        screenshot("07-stopped")
    }

    @Test fun test4_newPhotoIsSentRightAway() {
        compose.waitUntil(60_000) { compose.onAllNodesWithText("Sync now").fetchSemanticsNodes().isNotEmpty() }
        compose.waitUntil(60_000) { compose.onAllNodesWithText("Stop").fetchSemanticsNodes().isEmpty() }
        compose.onNodeWithText("Send new photos right away").performScrollTo().performClick()
        compose.onNodeWithText("2 seconds").performScrollTo().performClick()
        compose.onNodeWithText("Immediately").performClick()
        screenshot("08-instant-on")
        // Let any leftover sync (the 40 photos from the Stop test) finish first.
        waitFor("earlier photos to finish", 120_000) {
            val before = stats().getInt("uploads"); Thread.sleep(4_000); stats().getInt("uploads") == before
        }
        val before = stats().getInt("uploads")
        addPhotos("C", 2) // "take" two photos; nobody taps Sync
        waitFor("the new photos to arrive without tapping Sync", 60_000) { stats().getInt("uploads") - before >= 2 }
        screenshot("09-instant-sent")
    }

    private fun addNamed(names: List<String>): List<android.net.Uri> = names.mapIndexed { i, name ->
        val values = ContentValues().apply {
            put(MediaStore.Images.Media.DISPLAY_NAME, name)
            put(MediaStore.Images.Media.MIME_TYPE, "image/jpeg")
            put(MediaStore.Images.Media.RELATIVE_PATH, "DCIM/Camera")
        }
        val uri = context.contentResolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)!!
        val bmp = Bitmap.createBitmap(64, 48, Bitmap.Config.ARGB_8888).apply { eraseColor(Color.rgb(200, i * 40, 60)) }
        context.contentResolver.openOutputStream(uri)!!.use { bmp.compress(Bitmap.CompressFormat.JPEG, 90, it) }
        uri
    }

    private fun receivedFiles(): List<String> {
        val a = stats().getJSONArray("files"); return (0 until a.length()).map { a.getString(it) }
    }

    @Test fun test5_burstSendsBestShotAndShareSendsMore() {
        compose.waitUntil(60_000) { compose.onAllNodesWithText("Sync now").fetchSemanticsNodes().isNotEmpty() }
        val names = listOf("20261221_091500_001.jpg", "20261221_091500_002.jpg", "20261221_091500_003_COVER.jpg",
                           "20261221_091500_004.jpg", "20261221_091500_005.jpg")
        val uris = addNamed(names)
        waitFor("the burst to be handled", 90_000) { "20261221_091500_003_COVER.jpg" in receivedFiles() }
        Thread.sleep(5_000)
        val burstFiles = receivedFiles().filter { it.startsWith("20261221_091500") }
        assertEquals("only the best shot of the burst is sent", listOf("20261221_091500_003_COVER.jpg"), burstFiles)

        // Share another frame from the "Gallery".
        context.startActivity(android.content.Intent(android.content.Intent.ACTION_SEND)
            .setClass(context, ShareActivity::class.java)
            .setType("image/jpeg")
            .putExtra(android.content.Intent.EXTRA_STREAM, uris[1])
            .addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK or android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION))
        waitFor("the shared frame to arrive", 60_000) { "20261221_091500_002.jpg" in receivedFiles() }
        assertEquals(listOf("20261221_091500_002.jpg", "20261221_091500_003_COVER.jpg"),
            receivedFiles().filter { it.startsWith("20261221_091500") })
        screenshot("10-burst-and-share")
    }

    @Test fun test6_allShotsWithBurstAlbums() {
        compose.waitUntil(60_000) { compose.onAllNodesWithText("Sync now").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText("Best shot only").performScrollTo().performClick()
        compose.onNodeWithText("All shots, album per burst").performClick()
        screenshot("11-burst-mode")
        val tagged = stats().getInt("burstTagged")
        addNamed((1..4).map { "20261221_101500_00$it.jpg" })
        waitFor("all 4 frames, tagged for a burst album", 90_000) { stats().getInt("burstTagged") - tagged >= 4 }
    }

    @Test fun test7_hotspotScanFindsTheMac() {
        // The emulator's own small network stands in for a hotspot: the stand-in Mac is at 10.0.2.2.
        val found = kotlinx.coroutines.runBlocking { LocalScan.scan(listOf("10.0.2.")) }
        assertTrue("scan should find the Mac at 10.0.2.2, found $found", found.any { it.host == "10.0.2.2" && it.serviceName == "Test Mac" })
    }
}
