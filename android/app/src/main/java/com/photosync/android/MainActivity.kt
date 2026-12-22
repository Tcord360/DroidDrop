package com.photosync.android

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.LifecycleEventObserver
import androidx.work.WorkInfo
import androidx.work.WorkManager
import com.photosync.android.clip.ClipCard
import com.photosync.android.clip.ClipSyncService
import com.photosync.android.link.LinkCard
import com.photosync.android.link.LinkService
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        SyncWorker.armInstant(this) // make sure the new-photo watcher is running
        ClipSyncService.startIfOn(this)
        LinkService.startIfOn(this)
        setContent {
            MaterialTheme(colorScheme = if (isSystemDark()) darkColorScheme() else lightColorScheme()) {
                Surface(Modifier.fillMaxSize()) { App() }
            }
        }
    }

    private fun isSystemDark(): Boolean =
        (resources.configuration.uiMode and android.content.res.Configuration.UI_MODE_NIGHT_MASK) ==
            android.content.res.Configuration.UI_MODE_NIGHT_YES
}

private fun mediaPermissions(): Array<String> = when {
    Build.VERSION.SDK_INT >= 33 -> arrayOf(
        Manifest.permission.READ_MEDIA_IMAGES,
        Manifest.permission.READ_MEDIA_VIDEO,
        Manifest.permission.ACCESS_MEDIA_LOCATION,
        Manifest.permission.POST_NOTIFICATIONS,
    )
    Build.VERSION.SDK_INT >= 29 -> arrayOf(
        Manifest.permission.READ_EXTERNAL_STORAGE,
        Manifest.permission.ACCESS_MEDIA_LOCATION,
    )
    else -> arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
}

@Composable
private fun App() {
    val context = LocalContext.current
    val prefs = remember { Prefs(context) }
    val scope = rememberCoroutineScope()

    fun hasFullAccess(): Boolean {
        val p = if (Build.VERSION.SDK_INT >= 33) Manifest.permission.READ_MEDIA_IMAGES else Manifest.permission.READ_EXTERNAL_STORAGE
        return ContextCompat.checkSelfPermission(context, p) == PackageManager.PERMISSION_GRANTED
    }
    fun hasPartialAccess(): Boolean = Build.VERSION.SDK_INT >= 34 && !hasFullAccess() &&
        ContextCompat.checkSelfPermission(context, Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED) == PackageManager.PERMISSION_GRANTED

    var full by remember { mutableStateOf(hasFullAccess()) }
    var partial by remember { mutableStateOf(hasPartialAccess()) }
    var refresh by remember { mutableIntStateOf(0) } // bump to re-read prefs
    var lastResult by remember { mutableStateOf(prefs.lastResult) }
    // The sync runs in the background and writes its result to preferences; listen for it,
    // so the status line updates even after a sync that's over in a split second.
    DisposableEffect(Unit) {
        val sp = context.getSharedPreferences("photosync", android.content.Context.MODE_PRIVATE)
        val listener = android.content.SharedPreferences.OnSharedPreferenceChangeListener { _, key ->
            if (key == "lastResult") lastResult = prefs.lastResult
            if (key == "macWakeInterval" || key == "macRequirePhoneCharging" || key == "macPhoneMinBattery" || key == "host") refresh++
        }
        sp.registerOnSharedPreferenceChangeListener(listener)
        onDispose { sp.unregisterOnSharedPreferenceChangeListener(listener) }
    }

    // Re-check permissions & status whenever the app comes back to the front.
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle) {
        val obs = LifecycleEventObserver { _, e ->
            if (e == Lifecycle.Event.ON_RESUME) { full = hasFullAccess(); partial = hasPartialAccess(); refresh++ }
        }
        lifecycle.addObserver(obs)
        onDispose { lifecycle.removeObserver(obs) }
    }

    val permLauncher = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        full = hasFullAccess(); partial = hasPartialAccess()
    }

    // Live progress from the background worker.
    val wm = remember { WorkManager.getInstance(context) }
    val nowInfos by wm.getWorkInfosForUniqueWorkFlow(SyncWorker.NOW).collectAsState(initial = emptyList())
    val periodicInfos by wm.getWorkInfosForUniqueWorkFlow(SyncWorker.PERIODIC).collectAsState(initial = emptyList())
    val instantInfos by wm.getWorkInfosForUniqueWorkFlow(SyncWorker.INSTANT).collectAsState(initial = emptyList())
    val sharedInfos by wm.getWorkInfosByTagFlow(SharedUploads.TAG).collectAsState(initial = emptyList())
    // Show progress for every kind of sync: manual, every-30-minutes, and new-photo.
    val running = (nowInfos + periodicInfos + instantInfos + sharedInfos).firstOrNull { it.state == WorkInfo.State.RUNNING }
    val queued = nowInfos.any { it.state == WorkInfo.State.ENQUEUED }
    LaunchedEffect(running == null) { refresh++ }

    Column(
        Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 20.dp, vertical = 28.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        Text("DropDroid", style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.SemiBold)
        Text(
            "Sends your photos to your Mac, which adds them to iCloud Photos.",
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )

        val updates = remember { UpdateState(context, scope) }
        LaunchedEffect(refresh) { updates.checkQuietly() }
        // Up here when there's something to install, otherwise at the bottom.
        if (updates.latest != null) UpdateCard(updates)

        if (!full) {
            Card(Modifier.fillMaxWidth(), colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.errorContainer)) {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(
                        if (partial) "DropDroid can only see the photos you picked. Allow all photos to sync your whole library."
                        else "DropDroid needs access to your photos and videos.",
                    )
                    Button(onClick = { permLauncher.launch(mediaPermissions()) }) { Text("Allow access to all photos") }
                }
            }
        }

        key(refresh) {
            if (prefs.isPaired) PairedCard(prefs, onForget = {
                WorkManager.getInstance(context).cancelUniqueWork(SyncWorker.NOW)
                prefs.forgetMac(); LinkService.forget(context); SyncWorker.schedule(context); refresh++
            }) else PairingCard(prefs, onPaired = {
                SyncWorker.schedule(context); refresh++
            })
        }

        if (prefs.isPaired) {
            // ---- Sync status ----
            Card(Modifier.fillMaxWidth()) {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    if (running != null) {
                        val p = running.progress
                        val total = p.getInt(SyncWorker.KEY_TOTAL, 0)
                        val done = p.getInt(SyncWorker.KEY_DONE, 0)
                        Text(p.getString(SyncWorker.KEY_STAGE) ?: "Syncing…", maxLines = 1)
                        if (total > 0) {
                            LinearProgressIndicator(progress = { done / total.toFloat() }, Modifier.fillMaxWidth())
                            Text("$done of $total", style = MaterialTheme.typography.bodySmall)
                        } else LinearProgressIndicator(Modifier.fillMaxWidth())
                    } else {
                        Text(
                            when {
                                queued && prefs.wifiOnly -> "Waiting for Wi-Fi…"
                                queued -> "Waiting for network…"
                                else -> lastResult ?: "Not synced yet"
                            }
                        )
                        if (prefs.instantUpload) {
                            Text(
                                "New photos are sent " +
                                    if (prefs.instantDelaySeconds == 0) "right away" else "${prefs.instantDelaySeconds} s after you take them",
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                    Button(
                        onClick = { SyncWorker.syncNow(context) },
                        enabled = running == null && full,
                        modifier = Modifier.fillMaxWidth(),
                    ) { Text("Sync now") }
                    if (running != null) {
                        OutlinedButton(
                            onClick = {
                                // Ends whichever sync is running (manual or automatic);
                                // automatic syncing carries on at its next turn.
                                // The sync notices this between files (and mid-file) and
                                // finishes cleanly with "Stopped. Sent X of Y".
                                prefs.stopRequestedAt = System.currentTimeMillis()
                            },
                            modifier = Modifier.fillMaxWidth(),
                        ) { Text("Stop") }
                    }
                }
            }

            // ---- Options ----
            key(refresh) { OptionsCard(prefs) }

            key(refresh) { LinkCard(prefs) }
        }

        // Works on its own: the Mac side is the Clipboard Sync tool in MacMod's.
        key(refresh) { ClipCard() }

        if (updates.latest == null) UpdateCard(updates)
    }
}

/** What the Update button is doing. Android keeps settings and paired Macs when it installs over this version. */
private class UpdateState(private val context: Context, private val scope: CoroutineScope) {
    var status by mutableStateOf<String?>(null)
        private set
    /** Set when there's a newer version. */
    var latest by mutableStateOf<Updater.Release?>(null)
        private set
    var busy by mutableStateOf(false)
        private set
    var progress by mutableFloatStateOf(0f)
        private set
    private var checkedAt = 0L
    private var checking = false

    /** When the app opens, at most once an hour. Says nothing unless there's a newer version. */
    fun checkQuietly() {
        if (busy || checking || latest != null || (checkedAt != 0L && SystemClock.elapsedRealtime() - checkedAt < 3_600_000)) return
        checking = true
        scope.launch {
            withContext(Dispatchers.IO) { runCatching { Updater.fetchLatest() } }
                .onSuccess { checkedAt = SystemClock.elapsedRealtime(); found(it) }
            checking = false
        }
    }

    private fun found(release: Updater.Release) {
        if (release.build > Updater.currentBuild) { latest = release; status = null }
    }

    /** The button: looks for a newer version and installs it. */
    fun update() {
        if (busy) return
        busy = true; progress = 0f; status = "Checking…"
        scope.launch {
            try {
                val release = withContext(Dispatchers.IO) { Updater.fetchLatest() }
                found(release)
                if (latest == null) { status = "You have the latest version."; return@launch }
                status = "Downloading version 1.0.${release.build}…"
                val apk = withContext(Dispatchers.IO) { Updater.download(context) { p -> progress = p } }
                install(apk)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                status = "That didn't work: ${e.message}"
            } finally { busy = false }
        }
    }

    private fun install(apk: File) {
        when {
            Updater.sameSigner(context, apk) && !Updater.canInstall(context) -> {
                status = "Allow DropDroid to install updates, then come back and tap Update again."
                Updater.openInstallPermissionSettings(context)
            }
            Updater.sameSigner(context, apk) -> {
                status = "Confirm the update in the window that opens."
                Updater.install(context, apk)
            }
            Updater.saveToDownloads(context, apk) -> {
                status = "This version can't install over the one you have, so it's saved in Downloads.\n" +
                    "1. Uninstall DropDroid.\n2. Open PhotoSync-android.apk from Downloads.\n" +
                    "3. Pair with your Mac and choose Restore: your settings and history come back."
            }
            else -> {
                status = "Uninstall DropDroid, install the new version from the page that opens, then pair and choose Restore."
                Updater.openReleasePage(context)
            }
        }
    }
}

@Composable
private fun UpdateCard(state: UpdateState) {
    val latest = state.latest
    Card(Modifier.fillMaxWidth(), colors = if (latest == null) CardDefaults.cardColors()
        else CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.primaryContainer)) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(if (latest == null) "DropDroid ${BuildConfig.VERSION_NAME}" else "Version 1.0.${latest.build} is ready",
                        style = MaterialTheme.typography.titleSmall)
                    Text("Updating keeps your settings and paired devices.", style = MaterialTheme.typography.bodySmall)
                }
                Spacer(Modifier.width(12.dp))
                if (latest == null) OutlinedButton(onClick = state::update, enabled = !state.busy) { Text("Update") }
                else Button(onClick = state::update, enabled = !state.busy) { Text("Update") }
            }
            state.status?.let { Text(it, style = MaterialTheme.typography.bodySmall) }
            if (state.busy && state.progress > 0f) LinearProgressIndicator(progress = { state.progress }, Modifier.fillMaxWidth())
        }
    }
}

@Composable
private fun PairingCard(prefs: Prefs, onPaired: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var searching by remember { mutableStateOf(false) }
    var macs by remember { mutableStateOf<List<FoundMac>>(emptyList()) }
    var selected by remember { mutableStateOf<FoundMac?>(null) }
    var manualIp by remember { mutableStateOf("") }
    var showManual by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }

    fun search() {
        searching = true; error = null
        scope.launch {
            macs = runCatching { Discovery(context).discover() }.getOrDefault(emptyList())
            searching = false
            if (macs.isEmpty()) error = if (LocalScan.onWifi(context))
                "No Mac found. Make sure the DropDroid Mac app is open on the same Wi-Fi. School and office Wi-Fi often " +
                    "block devices from seeing each other: then turn on your phone's hotspot and connect the Mac to it."
            else "No Mac found. Make sure the DropDroid Mac app is open and on the same network."
        }
    }
    LaunchedEffect(Unit) { search() }

    Card(Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text("Connect to your Mac", style = MaterialTheme.typography.titleMedium)
            if (searching) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                    Spacer(Modifier.width(10.dp)); Text("Searching the network…")
                }
            }
            macs.forEach { mac ->
                OutlinedButton(onClick = { selected = mac }, modifier = Modifier.fillMaxWidth()) {
                    Text("${mac.serviceName}  ·  ${mac.host}")
                }
            }
            error?.let { Text(it, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall) }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                TextButton(onClick = { search() }, enabled = !searching) { Text("Search again") }
                TextButton(onClick = { showManual = !showManual }) { Text("Enter IP address") }
            }
            if (showManual) {
                OutlinedTextField(
                    value = manualIp, onValueChange = { manualIp = it.trim() },
                    label = { Text("Mac IP (shown in the Mac app)") },
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri),
                    modifier = Modifier.fillMaxWidth(),
                )
                Button(onClick = {
                    val host = manualIp.substringBefore(':')
                    val port = manualIp.substringAfter(':', "8765").toIntOrNull() ?: 8765
                    selected = FoundMac(serviceName = "", host = host, port = port)
                }, enabled = manualIp.isNotBlank()) { Text("Continue") }
            }
        }
    }

    selected?.let { mac ->
        PairDialog(mac, prefs, onDismiss = { selected = null }, onPaired = { selected = null; onPaired() })
    }
}

@Composable
private fun PairDialog(mac: FoundMac, prefs: Prefs, onDismiss: () -> Unit, onPaired: () -> Unit) {
    val scope = rememberCoroutineScope()
    var code by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var includeExisting by remember { mutableStateOf(true) }
    // After pairing: earlier installs on this Mac that we can restore from.
    var previous by remember { mutableStateOf<List<MacClient.PreviousPhone>?>(null) }
    // Saved only once the user has chosen, so the app doesn't count as paired halfway.
    var pending by remember { mutableStateOf<Pair<String, MacClient.PairResult>?>(null) }

    fun commitPairing() {
        val (name, pr) = pending ?: return
        prefs.host = mac.host
        prefs.port = mac.port
        prefs.serviceName = mac.serviceName.ifBlank { name }
        prefs.macName = pr.macName
        prefs.token = pr.token
        prefs.clearSyncedCache()
    }

    fun startFresh() {
        commitPairing()
        prefs.cutoffMs = if (includeExisting) 0L else System.currentTimeMillis()
        prefs.backUpToMac()
        onPaired()
    }

    fun restoreFrom(p: MacClient.PreviousPhone) {
        busy = true; error = null
        scope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching { MacClient(mac.host, mac.port, pending!!.second.token).restore(p.id) }
            }
            busy = false
            result.onSuccess { settings ->
                commitPairing()
                if (settings.length() > 0) prefs.applySettings(settings)
                else prefs.cutoffMs = if (includeExisting) 0L else System.currentTimeMillis()
                prefs.backUpToMac()
                onPaired()
            }.onFailure { error = it.message ?: "Restore failed" }
        }
    }

    val choices = previous
    if (choices != null) {
        AlertDialog(
            onDismissRequest = {},
            title = { Text("Restore from the Mac?") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("This Mac remembers these phones. Restoring brings back the settings and the list of photos already sent, so nothing is sent twice.")
                    choices.forEach { p ->
                        val date = java.text.DateFormat.getDateInstance(java.text.DateFormat.MEDIUM)
                            .format(java.util.Date(p.pairedAtMs))
                        OutlinedButton(onClick = { restoreFrom(p) }, enabled = !busy, modifier = Modifier.fillMaxWidth()) {
                            Column(Modifier.fillMaxWidth()) {
                                Text(p.name)
                                Text(
                                    "Paired $date · " + if (p.hasSettings) "settings and history" else "history only",
                                    style = MaterialTheme.typography.bodySmall,
                                )
                            }
                        }
                    }
                    error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
                }
            },
            confirmButton = {
                TextButton(onClick = { startFresh() }, enabled = !busy) { Text("Start fresh") }
            },
        )
        return
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Pair with ${mac.serviceName.ifBlank { mac.host }}") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text("Enter the 6-digit code shown in the DropDroid menu on your Mac.")
                OutlinedTextField(
                    value = code,
                    onValueChange = { code = it.filter(Char::isDigit).take(6) },
                    label = { Text("Pairing code") },
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.NumberPassword),
                )
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Checkbox(checked = includeExisting, onCheckedChange = { includeExisting = it })
                    Text("Also send photos already on this phone")
                }
                error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
            }
        },
        confirmButton = {
            Button(enabled = code.length == 6 && !busy, onClick = {
                busy = true; error = null
                scope.launch {
                    val result = withContext(Dispatchers.IO) {
                        runCatching {
                            val c = MacClient(mac.host, mac.port)
                            val name = c.ping()
                            name to c.pair(code, "${Build.MANUFACTURER} ${Build.MODEL}".trim())
                        }
                    }
                    busy = false
                    result.onSuccess { (name, pr) ->
                        pending = name to pr
                        if (pr.previous.isNotEmpty()) previous = pr.previous else startFresh()
                    }.onFailure {
                        error = if (it is java.net.SocketTimeoutException || it is java.net.ConnectException ||
                            it is java.net.NoRouteToHostException)
                            "Couldn't reach the Mac at ${mac.host}. If you're on school or office Wi-Fi, it probably blocks " +
                                "devices from talking to each other: use your phone's hotspot instead."
                        else it.message ?: "Couldn't reach the Mac"
                    }
                }
            }) { Text(if (busy) "Pairing…" else "Pair") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}

@Composable
private fun PairedCard(prefs: Prefs, onForget: () -> Unit) {
    var confirm by remember { mutableStateOf(false) }
    Card(Modifier.fillMaxWidth()) {
        Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(prefs.macName ?: "Mac", style = MaterialTheme.typography.titleMedium)
                Text("${prefs.host}:${prefs.port}", style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant)
                if (prefs.macWakeIntervalMinutes > 0) {
                    Text("Wakes every ${prefs.macWakeIntervalMinutes} min while asleep to receive photos" +
                        when {
                            prefs.macRequirePhoneCharging -> " (only while this phone charges)"
                            prefs.macPhoneMinBattery > 0 -> " (only above ${prefs.macPhoneMinBattery}% battery)"
                            else -> ""
                        },
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
            TextButton(onClick = { confirm = true }) { Text("Unpair") }
        }
    }
    if (confirm) AlertDialog(
        onDismissRequest = { confirm = false },
        title = { Text("Unpair this Mac?") },
        text = { Text("Photos already on the Mac stay there. You can pair again any time.") },
        confirmButton = { TextButton(onClick = { confirm = false; onForget() }) { Text("Unpair") } },
        dismissButton = { TextButton(onClick = { confirm = false }) { Text("Cancel") } },
    )
}

@Composable
private fun OptionsCard(prefs: Prefs) {
    val context = LocalContext.current
    var videos by remember { mutableStateOf(prefs.includeVideos) }
    var camera by remember { mutableStateOf(prefs.cameraOnly) }
    var wifi by remember { mutableStateOf(prefs.wifiOnly) }
    var auto by remember { mutableStateOf(prefs.autoSync) }
    var recheck by remember { mutableStateOf(false) }
    var instant by remember { mutableStateOf(prefs.instantUpload) }
    var bursts by remember { mutableStateOf(prefs.burstMode) }
    var hotspot by remember { mutableStateOf(prefs.hotspotFallback) }
    var delay by remember { mutableIntStateOf(prefs.instantDelaySeconds) }

    Card(Modifier.fillMaxWidth()) {
        Column(Modifier.padding(vertical = 8.dp)) {
            OptionRow("Include videos", null, videos) {
                videos = it; prefs.includeVideos = it; prefs.backUpToMac()
                SyncWorker.armInstant(context, androidx.work.ExistingWorkPolicy.REPLACE)
            }
            OptionRow("Camera photos only", "Skip screenshots, WhatsApp images and downloads", camera) {
                camera = it; prefs.cameraOnly = it; prefs.backUpToMac()
            }
            OptionRow(
                "Use my hotspot when Wi-Fi blocks the Mac",
                "School and office Wi-Fi often block devices from reaching each other. Connect the Mac to your phone's hotspot and new photos go over it, without using mobile data.",
                hotspot,
            ) {
                hotspot = it; prefs.hotspotFallback = it; prefs.backUpToMac()
                SyncWorker.armInstant(context, androidx.work.ExistingWorkPolicy.REPLACE)
            }
            BurstRow(bursts) { bursts = it; prefs.burstMode = it; prefs.backUpToMac() }
            OptionRow("Only on Wi-Fi", null, wifi) {
                wifi = it; prefs.wifiOnly = it; SyncWorker.schedule(context)
                SyncWorker.armInstant(context, androidx.work.ExistingWorkPolicy.REPLACE); prefs.backUpToMac()
            }
            OptionRow("Sync automatically", "Checks for new photos about every 30 minutes", auto) {
                auto = it; prefs.autoSync = it; SyncWorker.schedule(context); prefs.backUpToMac()
            }
            OptionRow(
                "Send new photos right away",
                "When you take a photo it goes to the Mac within seconds. If the Mac is asleep, it goes at its next wake-up.",
                instant,
            ) {
                instant = it; prefs.instantUpload = it
                SyncWorker.armInstant(context, androidx.work.ExistingWorkPolicy.REPLACE); prefs.backUpToMac()
            }
            if (instant) {
                DelayRow(delay) {
                    delay = it; prefs.instantDelaySeconds = it
                    SyncWorker.armInstant(context, androidx.work.ExistingWorkPolicy.REPLACE); prefs.backUpToMac()
                }
            }
            HorizontalDivider(Modifier.padding(vertical = 4.dp))
            TextButton(onClick = { recheck = true }, modifier = Modifier.padding(horizontal = 8.dp)) {
                Text("Re-check all photos with the Mac")
            }
        }
    }
    if (recheck) AlertDialog(
        onDismissRequest = { recheck = false },
        title = { Text("Re-check all photos?") },
        text = { Text("The phone forgets what it has sent and asks the Mac again. Nothing is uploaded twice: the Mac only accepts photos it doesn't already have.") },
        confirmButton = { TextButton(onClick = {
            recheck = false; prefs.clearSyncedCache(); SyncWorker.syncNow(context)
        }) { Text("Re-check") } },
        dismissButton = { TextButton(onClick = { recheck = false }) { Text("Cancel") } },
    )
}

@Composable
private fun OptionRow(title: String, subtitle: String?, checked: Boolean, onChange: (Boolean) -> Unit) {
    Row(
        Modifier
            .fillMaxWidth()
            // The whole row is tappable, not just the switch.
            .toggleable(value = checked, role = androidx.compose.ui.semantics.Role.Switch, onValueChange = onChange)
            .padding(horizontal = 16.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text(title)
            subtitle?.let {
                Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        Switch(checked = checked, onCheckedChange = null)
    }
}

@Composable
private fun DelayRow(seconds: Int, onChange: (Int) -> Unit) {
    var open by remember { mutableStateOf(false) }
    fun label(s: Int) = if (s == 0) "Immediately" else "$s seconds"
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 2.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text("Wait after taking a photo")
            Text("Waiting a moment sends a burst of shots together",
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Box {
            TextButton(onClick = { open = true }) { Text(label(seconds)) }
            DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
                listOf(0, 1, 2, 5, 8, 10).forEach { s ->
                    DropdownMenuItem(text = { Text(label(s)) }, onClick = { open = false; onChange(s) })
                }
            }
        }
    }
}

@Composable
private fun BurstRow(mode: BurstMode, onChange: (BurstMode) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 2.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text("Burst shots")
            Text(mode.description, style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Box {
            TextButton(onClick = { open = true }) { Text(mode.label) }
            DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
                BurstMode.entries.forEach { m ->
                    DropdownMenuItem(
                        text = {
                            Column {
                                Text(m.label)
                                Text(m.description, style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                        },
                        onClick = { open = false; onChange(m) },
                    )
                }
            }
        }
    }
}
