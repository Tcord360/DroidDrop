package com.photosync.android

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import androidx.activity.ComponentActivity
import androidx.annotation.DrawableRes
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.LifecycleEventObserver
import androidx.work.WorkInfo
import androidx.work.WorkManager
import com.photosync.android.cable.Cable
import com.photosync.android.clip.ClipCard
import com.photosync.android.clip.ClipSyncService
import com.photosync.android.link.LinkCard
import com.photosync.android.control.PhoneScreen
import com.photosync.android.link.LinkService
import com.photosync.android.ui.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

class MainActivity : ComponentActivity() {
    companion object {
        private const val MAC_TAB = "macTab"
        /** Opens the app on the Mac tab. */
        fun macTab(context: Context): Intent = Intent(context, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP).putExtra(MAC_TAB, true)
        private fun startTab(activity: ComponentActivity) = if (activity.intent.getBooleanExtra(MAC_TAB, false)) Tab.MAC else Tab.PHOTOS
    }

    override fun onResume() {
        super.onResume()
        PhoneScreen.appOpened(this)
        if (!Cable.isUp) Cable.openAccessory(this, ask = true)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        Cable.start(this)
        SyncWorker.armInstant(this) // make sure the new-photo watcher is running
        ClipSyncService.startIfOn(this)
        LinkService.startIfOn(this)
        enableEdgeToEdge()
        Updater.seen(this)
        setContent { DroidDropTheme { App(startTab(this)) } }
    }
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

private enum class Tab(val label: String, val title: String, @DrawableRes val icon: Int, @DrawableRes val selectedIcon: Int) {
    PHOTOS("Photos", "DroidDrop", R.drawable.sym_photo_library, R.drawable.sym_photo_library_fill),
    MAC("Mac", "Your Mac", R.drawable.sym_laptop_mac, R.drawable.sym_laptop_mac_fill),
    SETTINGS("Settings", "Settings", R.drawable.sym_settings, R.drawable.sym_settings_fill),
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun App(start: Tab) {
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
    var resumed by remember { mutableIntStateOf(0) } // counts the times the app came to the front
    var tab by rememberSaveable { mutableStateOf(start) }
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
            if (e == Lifecycle.Event.ON_RESUME) { full = hasFullAccess(); partial = hasPartialAccess(); refresh++; resumed++ }
        }
        lifecycle.addObserver(obs)
        onDispose { lifecycle.removeObserver(obs) }
    }

    val permLauncher = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        full = hasFullAccess(); partial = hasPartialAccess()
    }

    // Live progress from the background worker.
    // WorkManager's news comes from its own thread. Compose already takes it to the main thread in the app, but not in its tests.
    val main = Dispatchers.Main.immediate
    val wm = remember { WorkManager.getInstance(context) }
    val nowInfos by wm.getWorkInfosForUniqueWorkFlow(SyncWorker.NOW).collectAsState(emptyList(), main)
    val periodicInfos by wm.getWorkInfosForUniqueWorkFlow(SyncWorker.PERIODIC).collectAsState(emptyList(), main)
    val instantInfos by wm.getWorkInfosForUniqueWorkFlow(SyncWorker.INSTANT).collectAsState(emptyList(), main)
    val sharedInfos by wm.getWorkInfosByTagFlow(SharedUploads.TAG).collectAsState(emptyList(), main)
    // Show progress for every kind of sync: manual, every-30-minutes, and new-photo.
    val running = (nowInfos + periodicInfos + instantInfos + sharedInfos).firstOrNull { it.state == WorkInfo.State.RUNNING }
    val queued = nowInfos.any { it.state == WorkInfo.State.ENQUEUED }
    LaunchedEffect(running == null) { refresh++ }

    val updates = remember { UpdateState(context, scope) }
    LaunchedEffect(refresh) { updates.checkQuietly() }

    val paired = remember(refresh) { prefs.isPaired }

    // Every tab starts at its top.
    val bar = TopAppBarDefaults.exitUntilCollapsedScrollBehavior(key(tab) { rememberTopAppBarState() })
    val scroll = key(tab) { rememberScrollState() }
    Scaffold(
        Modifier.nestedScroll(bar.nestedScrollConnection),
        topBar = {
            LargeTopAppBar(title = { Text(tab.title) }, scrollBehavior = bar, colors = TopAppBarDefaults.topAppBarColors(
                containerColor = MaterialTheme.colorScheme.background, scrolledContainerColor = MaterialTheme.colorScheme.background))
        },
        bottomBar = {
            NavigationBar {
                Tab.entries.forEach { t ->
                    NavigationBarItem(
                        selected = t == tab, onClick = { tab = t }, label = { Text(t.label) },
                        icon = { Icon(painterResource(if (t == tab) t.selectedIcon else t.icon), contentDescription = null, Modifier.size(24.dp)) },
                    )
                }
            }
        },
    ) { inner ->
        Column(
            Modifier
                .fillMaxSize()
                .padding(inner)
                .consumeWindowInsets(inner)
                .imePadding()
                .verticalScroll(scroll)
                .padding(start = 16.dp, end = 16.dp, top = 8.dp, bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(24.dp),
        ) {
            if (updates.latest != null) UpdateBanner(updates)
            when (tab) {
                Tab.PHOTOS -> {
                    if (!full) Group {
                        Block {
                            Text(if (partial) "Allow all photos" else "Allow access to your photos", style = MaterialTheme.typography.titleLarge)
                            Detail(if (partial) "DroidDrop can only see the photos you picked. Allow all of them to sync your whole library."
                                else "DroidDrop needs your photos and videos to send them to your Mac.")
                            BigButton("Allow access to all photos") { permLauncher.launch(mediaPermissions()) }
                        }
                    }
                    // Not redrawn from scratch on a refresh: that would throw away a half-typed address.
                    if (!paired) PairingCard(prefs, onPaired = { SyncWorker.schedule(context); refresh++ })
                    else {
                        SyncCard(prefs, running, queued, lastResult, canSync = full)
                        key(refresh) { PhotoOptions(prefs) }
                    }
                }
                Tab.MAC -> {
                    if (paired) LinkCard(prefs, resumed)
                    // Works on its own, with its own pairing.
                    ClipCard(resumed)
                }
                Tab.SETTINGS -> {
                    key(refresh) {
                        if (paired) PairedMac(prefs, onForget = {
                            WorkManager.getInstance(context).cancelUniqueWork(SyncWorker.NOW)
                            prefs.forgetMac(); LinkService.forget(context); SyncWorker.schedule(context); refresh++
                        })
                    }
                    if (updates.latest == null) AppVersion(updates)
                }
            }
        }
    }
}

/** What the photo sync is doing, and the button to start or stop it. */
@Composable
private fun SyncCard(prefs: Prefs, running: WorkInfo?, queued: Boolean, lastResult: String?, canSync: Boolean) {
    val context = LocalContext.current
    Group {
        Block {
            if (running != null) {
                val total = running.progress.getInt(SyncWorker.KEY_TOTAL, 0)
                val done = running.progress.getInt(SyncWorker.KEY_DONE, 0)
                Text(running.progress.getString(SyncWorker.KEY_STAGE) ?: "Syncing…", style = MaterialTheme.typography.headlineSmall, maxLines = 1)
                Detail(if (total > 0) "$done of $total" else "To ${prefs.macName ?: "your Mac"}")
                if (total > 0) LinearProgressIndicator(progress = { done / total.toFloat() }, Modifier.fillMaxWidth())
                else LinearProgressIndicator(Modifier.fillMaxWidth())
            } else {
                // "Sent 8 photos · 14:03" becomes a headline with the time below it.
                val result = lastResult ?: "Not synced yet"
                val time = result.substringAfterLast(" · ", "")
                Text(
                    when {
                        queued && prefs.wifiOnly -> "Waiting for Wi-Fi…"
                        queued -> "Waiting for network…"
                        else -> result.removeSuffix(" · $time")
                    },
                    style = MaterialTheme.typography.headlineSmall,
                )
                val mac = "To ${prefs.macName ?: "your Mac"}"
                Detail(if (queued || time.isEmpty()) mac else "$mac · $time")
            }
            Spacer(Modifier.height(4.dp))
            if (running == null) BigButton("Sync now", R.drawable.sym_sync, enabled = canSync) { SyncWorker.syncNow(context) }
            // Ends whichever sync is running (manual or automatic); automatic syncing carries on at its next turn.
            // The sync notices this between files (and mid-file) and finishes cleanly with "Stopped. Sent X of Y".
            else BigButton("Stop", R.drawable.sym_stop, tonal = true) { prefs.stopRequestedAt = System.currentTimeMillis() }
        }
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
    /** Downloaded, and Android is putting it in place. */
    var installing by mutableStateOf(false)
        private set
    private var checkedAt = 0L
    private var checking = false

    /** When the app opens, at most once an hour. Says nothing unless there's a newer version. */
    fun checkQuietly() {
        if (busy || checking || latest != null || (checkedAt != 0L && SystemClock.elapsedRealtime() - checkedAt < 3_600_000)) return
        checking = true
        scope.launch {
            // The network is often not there yet right after the phone started or left airplane mode.
            for (wait in longArrayOf(0, 5_000, 15_000)) {
                delay(wait)
                val release = withContext(Dispatchers.IO) { runCatching { Updater.fetchLatest() } }.getOrNull() ?: continue
                checkedAt = SystemClock.elapsedRealtime()
                if (!busy) found(release)
                break
            }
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
                install(apk, release.build)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                status = "That didn't work: ${e.message}"
            } finally { busy = false }
        }
    }

    private suspend fun install(apk: File, build: Int) {
        when {
            Updater.sameSigner(context, apk) && !Updater.canInstall(context) -> {
                status = "Allow DroidDrop to install updates, then come back and tap Update again."
                Updater.openInstallPermissionSettings(context)
            }
            Updater.sameSigner(context, apk) -> {
                status = "Installing… DroidDrop closes when it's done."
                installing = true
                try { status = Updater.install(context, apk, build) } finally { installing = false }
            }
            Updater.saveToDownloads(context, apk) -> {
                status = "This version can't install over the one you have, so it's saved in Downloads.\n" +
                    "1. Uninstall DroidDrop.\n2. Open DroidDrop-android.apk from Downloads.\n" +
                    "3. Pair with your Mac and choose Restore: your settings and history come back."
            }
            else -> {
                status = "Uninstall DroidDrop, install the new version from the page that opens, then pair and choose Restore."
                Updater.openReleasePage(context)
            }
        }
    }
}

/** On every tab while there's something to install. */
@Composable
private fun UpdateBanner(state: UpdateState) {
    val latest = state.latest ?: return
    Surface(Modifier.fillMaxWidth(), shape = RoundedCornerShape(24.dp), color = MaterialTheme.colorScheme.primary) {
        Column(Modifier.padding(start = 20.dp, end = 16.dp, top = 16.dp, bottom = 16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text("Version 1.0.${latest.build} is ready", style = MaterialTheme.typography.titleMedium)
                    Text("Keeps your settings and pairing", style = MaterialTheme.typography.bodyMedium)
                }
                Spacer(Modifier.width(12.dp))
                Button(onClick = state::update, enabled = !state.busy, colors = ButtonDefaults.buttonColors(
                    containerColor = MaterialTheme.colorScheme.onPrimary, contentColor = MaterialTheme.colorScheme.primary,
                    disabledContainerColor = MaterialTheme.colorScheme.onPrimary.copy(alpha = 0.3f),
                    disabledContentColor = MaterialTheme.colorScheme.onPrimary)) { Text("Update") }
            }
            state.status?.let { Text(it, style = MaterialTheme.typography.bodyMedium) }
            val bar = MaterialTheme.colorScheme.onPrimary
            if (state.installing) LinearProgressIndicator(Modifier.fillMaxWidth(), color = bar, trackColor = bar.copy(alpha = 0.3f))
            else if (state.busy && state.progress > 0f) LinearProgressIndicator(progress = { state.progress }, Modifier.fillMaxWidth(),
                color = bar, trackColor = bar.copy(alpha = 0.3f))
        }
    }
}

@Composable
private fun AppVersion(state: UpdateState) = Group("App") {
    Item(R.drawable.sym_download, "DroidDrop ${BuildConfig.VERSION_NAME}", state.status ?: "Updating keeps your settings and paired devices") {
        OutlinedButton(onClick = state::update, enabled = !state.busy) { Text("Update") }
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
                "No Mac found. Make sure the DroidDrop Mac app is open on the same Wi-Fi. School and office Wi-Fi often " +
                    "block devices from seeing each other: then turn on your phone's hotspot and connect the Mac to it."
            else "No Mac found. Make sure the DroidDrop Mac app is open and on the same network."
        }
    }
    LaunchedEffect(Unit) { search() }

    Group {
        Block {
            Text("Connect to your Mac", style = MaterialTheme.typography.headlineSmall)
            Detail("Your photos go to your Mac, which adds them to iCloud Photos.")
            if (searching) Searching("Searching the network…")
            error?.let { Detail(it, error = true) }
        }
        macs.forEach { mac -> Item(R.drawable.sym_laptop_mac, mac.serviceName, if (mac.host == Cable.HOST) "Connected with a cable" else mac.host, onClick = { selected = mac }) }
        Item(R.drawable.sym_refresh, "Search again", onClick = { if (!searching) search() })
        Item(R.drawable.sym_edit, "Enter IP address", onClick = { showManual = !showManual })
        if (showManual) Block {
            OutlinedTextField(
                value = manualIp, onValueChange = { manualIp = it.trim() },
                label = { Text("Mac IP (shown in the Mac app)") },
                singleLine = true, shape = RoundedCornerShape(16.dp),
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri),
                modifier = Modifier.fillMaxWidth(),
            )
            BigButton("Continue", enabled = manualIp.isNotBlank()) {
                val host = manualIp.substringBefore(':')
                val port = manualIp.substringAfter(':', "8765").toIntOrNull() ?: 8765
                selected = FoundMac(serviceName = "", host = host, port = port)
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
        if (mac.host == Cable.HOST) Cable.paired()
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
                if (mac.host == Cable.HOST) Cable.paired()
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
                Text("Enter the 6-digit code shown in the DroidDrop menu on your Mac.")
                OutlinedTextField(
                    value = code,
                    onValueChange = { code = it.filter(Char::isDigit).take(6) },
                    label = { Text("Pairing code") },
                    singleLine = true, shape = RoundedCornerShape(16.dp),
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.NumberPassword),
                )
                Row(
                    Modifier.fillMaxWidth().toggleable(value = includeExisting, role = Role.Checkbox, onValueChange = { includeExisting = it })
                        .padding(vertical = 12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Checkbox(checked = includeExisting, onCheckedChange = null)
                    Spacer(Modifier.width(12.dp))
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

/** The paired Mac, on the Settings tab. */
@Composable
private fun PairedMac(prefs: Prefs, onForget: () -> Unit) {
    val context = LocalContext.current
    var recheck by remember { mutableStateOf(false) }
    var unpair by remember { mutableStateOf(false) }
    val cable by Cable.state.collectAsState()
    Group("Paired Mac") {
        Item(R.drawable.sym_laptop_mac, prefs.macName ?: "Mac",
            if (cable?.ours == true) "Connected with a cable" else if (prefs.host == Cable.HOST) "Paired over the cable" else "${prefs.host}:${prefs.port}")
        if (prefs.macWakeIntervalMinutes > 0) Item(R.drawable.sym_schedule, "Wakes every ${prefs.macWakeIntervalMinutes} minutes",
            "To receive photos while it's asleep" + when {
                prefs.macRequirePhoneCharging -> ", only while this phone charges"
                prefs.macPhoneMinBattery > 0 -> ", only above ${prefs.macPhoneMinBattery}% battery"
                else -> ""
            })
        Item(R.drawable.sym_history, "Re-check all photos", "Ask the Mac again which photos it has", onClick = { recheck = true })
        Item(R.drawable.sym_link_off, "Unpair", onClick = { unpair = true })
    }
    if (recheck) ConfirmDialog("Re-check all photos?",
        "The phone forgets what it has sent and asks the Mac again. Nothing is uploaded twice: the Mac only accepts photos it doesn't already have.",
        "Re-check", onDismiss = { recheck = false }, onConfirm = { prefs.clearSyncedCache(); SyncWorker.syncNow(context) })
    if (unpair) ConfirmDialog("Unpair this Mac?", "Photos already on the Mac stay there. You can pair again any time.",
        "Unpair", onDismiss = { unpair = false }, onConfirm = onForget)
}

@Composable
private fun PhotoOptions(prefs: Prefs) {
    val context = LocalContext.current
    var videos by remember { mutableStateOf(prefs.includeVideos) }
    var camera by remember { mutableStateOf(prefs.cameraOnly) }
    var wifi by remember { mutableStateOf(prefs.wifiOnly) }
    var auto by remember { mutableStateOf(prefs.autoSync) }
    var instant by remember { mutableStateOf(prefs.instantUpload) }
    var bursts by remember { mutableStateOf(prefs.burstMode) }
    var hotspot by remember { mutableStateOf(prefs.hotspotFallback) }
    var delay by remember { mutableIntStateOf(prefs.instantDelaySeconds) }
    var pickBursts by remember { mutableStateOf(false) }
    var pickDelay by remember { mutableStateOf(false) }
    fun rearm() = SyncWorker.armInstant(context, androidx.work.ExistingWorkPolicy.REPLACE)
    fun label(s: Int) = if (s == 0) "Immediately" else "$s seconds"

    Group("What to send") {
        SwitchItem(R.drawable.sym_videocam, "Include videos", checked = videos) {
            videos = it; prefs.includeVideos = it; prefs.backUpToMac(); rearm()
        }
        SwitchItem(R.drawable.sym_photo_camera, "Camera photos only", "Skip screenshots, WhatsApp images and downloads", camera) {
            camera = it; prefs.cameraOnly = it; prefs.backUpToMac()
        }
        Item(R.drawable.sym_burst_mode, "Burst shots", bursts.label, onClick = { pickBursts = true })
    }
    Group("When to send") {
        SwitchItem(R.drawable.sym_bolt, "Send new photos right away", "Within seconds, or when the Mac next wakes up", instant) {
            instant = it; prefs.instantUpload = it; rearm(); prefs.backUpToMac()
        }
        if (instant) Item(R.drawable.sym_timer, "Wait after taking a photo", label(delay), onClick = { pickDelay = true })
        SwitchItem(R.drawable.sym_schedule, "Sync automatically", "Checks for new photos about every 30 minutes", auto) {
            auto = it; prefs.autoSync = it; SyncWorker.schedule(context); prefs.backUpToMac()
        }
        SwitchItem(R.drawable.sym_wifi, "Only on Wi-Fi", checked = wifi) {
            wifi = it; prefs.wifiOnly = it; SyncWorker.schedule(context); rearm(); prefs.backUpToMac()
        }
        SwitchItem(R.drawable.sym_wifi_tethering, "Use my hotspot when Wi-Fi blocks the Mac",
            "For school and office Wi-Fi. Connect the Mac to your hotspot; it doesn't use mobile data.", hotspot) {
            hotspot = it; prefs.hotspotFallback = it; prefs.backUpToMac(); rearm()
        }
    }

    if (pickBursts) ChoiceDialog("Burst shots", BurstMode.entries.map { Choice(it, it.label, it.description) }, bursts, onDismiss = { pickBursts = false }) {
        pickBursts = false; bursts = it; prefs.burstMode = it; prefs.backUpToMac()
    }
    if (pickDelay) ChoiceDialog("Wait after taking a photo", listOf(0, 1, 2, 5, 8, 10).map { Choice(it, label(it)) }, delay, onDismiss = { pickDelay = false }) {
        pickDelay = false; delay = it; prefs.instantDelaySeconds = it; rearm(); prefs.backUpToMac()
    }
}
