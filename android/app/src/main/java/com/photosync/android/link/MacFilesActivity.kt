package com.photosync.android.link

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Bundle
import android.provider.OpenableColumns
import android.text.format.DateUtils
import android.text.format.Formatter
import android.util.LruCache
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.annotation.DrawableRes
import androidx.compose.foundation.Image
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.photosync.android.R
import com.photosync.android.ui.*
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext

/** The Mac's files: look around, open, change, download and add. */
class MacFilesActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent { DroidDropTheme { MacFilesScreen(onClose = ::finish) } }
    }
}

/** Downloads go on when the screen closes. */
private object MacDownloads {
    /** How far each one is, in percent, by the path on the Mac. */
    val running = MutableStateFlow<Map<String, Int>>(emptyMap())
    val message = MutableStateFlow<String?>(null)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val oneByOne = Semaphore(1)

    fun start(context: Context, file: MacFile) {
        val app = context.applicationContext
        if (file.path in running.value) return
        running.update { it + (file.path to 0) }
        scope.launch {
            oneByOne.withPermit {
                message.value = try {
                    val target = Downloads.target(app, FileReceiver.safeName(file.name))
                    try {
                        target.output.use { out ->
                            MacFiles.download(app, file, out) { at -> running.update { it + (file.path to (at * 100 / file.size).toInt()) } }
                        }
                        target.finish()
                    } catch (e: Exception) { runCatching { target.abandon() }; throw e }
                    "${file.name} is in Download"
                } catch (e: Exception) { "${file.name} wasn't downloaded. ${e.message.orEmpty()}" }
            }
            running.update { it - file.path }
        }
    }
}

private object Thumbnails {
    private val cache = LruCache<String, ImageBitmap>(200)
    private val few = Semaphore(2)

    fun known(file: MacFile): ImageBitmap? = cache.get(file.path + file.rev)

    suspend fun load(context: Context, file: MacFile): ImageBitmap? = known(file) ?: few.withPermit {
        withContext(Dispatchers.IO) {
            runCatching { MacFiles.thumbnail(context, file.path, 128).let { BitmapFactory.decodeByteArray(it, 0, it.size) }.asImageBitmap() }.getOrNull()
        }?.also { cache.put(file.path + file.rev, it) }
    }
}

private sealed interface Shown {
    data object Loading : Shown
    data class Items(val files: List<MacFile>) : Shown
    data class Problem(val code: String, val text: String) : Shown
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun MacFilesScreen(onClose: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val macName = remember { LinkPrefs(context).macName }
    // The folders on the way here, as path and name. Empty is the top: home, iCloud Drive and other disks.
    var trail by rememberSaveable { mutableStateOf(listOf<String>()) }
    var names by rememberSaveable { mutableStateOf(listOf<String>()) }
    var byDate by rememberSaveable { mutableStateOf(false) }
    var again by remember { mutableIntStateOf(0) }
    var shown by remember { mutableStateOf<Shown>(Shown.Loading) }
    var slow by remember { mutableStateOf(false) }
    var chosen by remember { mutableStateOf<MacFile?>(null) }
    var rename by remember { mutableStateOf<MacFile?>(null) }
    var trash by remember { mutableStateOf<MacFile?>(null) }
    var newFolder by remember { mutableStateOf(false) }
    var menu by remember { mutableStateOf(false) }
    val info by LinkService.mac.collectAsState()
    val waiting by MacEdits.waiting.collectAsState()
    val arrived by MacEdits.arrived.collectAsState()
    val downloads by MacDownloads.running.collectAsState()
    val message by MacDownloads.message.collectAsState()
    val snackbar = remember { SnackbarHostState() }
    val folder = trail.lastOrNull()

    LaunchedEffect(message) { message?.let { MacDownloads.message.value = null; scope.launch { snackbar.showSnackbar(it) } } }
    LaunchedEffect(folder) { shown = Shown.Loading }
    LaunchedEffect(folder, again, info?.files, arrived) {
        slow = false
        val hint = launch { delay(3_000); slow = true }
        shown = withContext(Dispatchers.IO) {
            try { Shown.Items(if (folder == null) MacFiles.roots(context) else MacFiles.list(context, folder)) }
            catch (e: MacFileException) { Shown.Problem(e.code, e.message.orEmpty()) }
            catch (e: Exception) { Shown.Problem("failed", "That didn't work. Try again.") }
        }
        hint.cancel()
        slow = false
        if ((shown as? Shown.Problem)?.code == "ask") LinkService.askForFiles()
    }

    fun up() { if (trail.isEmpty()) onClose() else { trail = trail.dropLast(1); names = names.dropLast(1) } }
    fun say(text: String) { scope.launch { snackbar.showSnackbar(text) } }
    /** Does something on the Mac, then shows the folder as it is now. */
    fun change(what: () -> Unit) {
        scope.launch {
            withContext(Dispatchers.IO) { runCatching(what) }.onFailure { say(it.message ?: "That didn't work") }
            again++
        }
    }
    fun start(intent: Intent) {
        try { context.startActivity(intent) } catch (_: ActivityNotFoundException) { say("No app on this phone can open this kind of file") }
    }
    fun tapped(file: MacFile) = when (file.kind) {
        MacFile.Kind.FOLDER -> { trail = trail + file.path; names = names + file.name }
        MacFile.Kind.FILE -> start(viewing(context, file, Intent.ACTION_VIEW))
        MacFile.Kind.PACKAGE -> say("${file.name} only opens on the Mac")
    }

    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        if (folder != null && uris.isNotEmpty()) change { uris.forEach { add(context, folder, it) } }
    }

    BackHandler(enabled = trail.isNotEmpty(), onBack = ::up)
    Scaffold(
        snackbarHost = { SnackbarHost(snackbar) },
        topBar = {
            TopAppBar(
                title = { Text(names.lastOrNull() ?: macName, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                navigationIcon = { IconButton(onClick = ::up) { Icon(painterResource(R.drawable.sym_arrow_back), "Back", Modifier.size(24.dp)) } },
                actions = {
                    if (folder != null) IconButton(onClick = { picker.launch(arrayOf("*/*")) }) {
                        Icon(painterResource(R.drawable.sym_upload), "Add files", Modifier.size(24.dp))
                    }
                    Box {
                        IconButton(onClick = { menu = true }) { Icon(painterResource(R.drawable.sym_more_vert), "More", Modifier.size(24.dp)) }
                        DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                            @Composable fun Choice(text: String, action: () -> Unit) = DropdownMenuItem(text = { Text(text) }, onClick = { menu = false; action() })
                            if (folder != null) {
                                Choice("New folder") { newFolder = true }
                                Choice(if (byDate) "Sort by name" else "Newest first") { byDate = !byDate }
                            }
                            Choice("Refresh") { again++ }
                        }
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = MaterialTheme.colorScheme.background),
            )
        },
    ) { inner ->
        Column(Modifier.fillMaxSize().padding(inner).consumeWindowInsets(inner)) {
            if (waiting.isNotEmpty()) Note(if (waiting.size == 1) "Saving ${waiting[0]} on your Mac…" else "Saving ${waiting.size} files on your Mac…")
            when (val s = shown) {
                Shown.Loading -> Column(Modifier.padding(24.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Searching("Opening…")
                    if (slow) Detail("If this is the first time, macOS may be asking on your Mac whether this folder can be opened. Click Allow there.")
                }
                is Shown.Problem -> Problem(s) { shown = Shown.Loading; again++ }
                is Shown.Items -> {
                    val files = remember(s, byDate) { if (folder == null) s.files else s.files.sortedWith(if (byDate) MacFile.BY_DATE else MacFile.BY_NAME) }
                    if (files.isEmpty()) Note("This folder is empty")
                    // Each folder starts at its top.
                    key(folder) {
                        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(start = 16.dp, end = 16.dp, bottom = 24.dp),
                            verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            itemsIndexed(files, key = { _, f -> f.path }) { i, f ->
                                val top = if (i == 0) 24.dp else 4.dp
                                val bottom = if (i == files.lastIndex) 24.dp else 4.dp
                                FileRow(f, RoundedCornerShape(top, top, bottom, bottom), downloads[f.path], onClick = { tapped(f) },
                                    onMore = if (folder == null) null else ({ chosen = f }))
                            }
                        }
                    }
                }
            }
        }
    }

    chosen?.let { file ->
        ModalBottomSheet(onDismissRequest = { chosen = null }) {
            Text(file.name, Modifier.padding(horizontal = 24.dp, vertical = 8.dp), style = MaterialTheme.typography.titleMedium, maxLines = 2, overflow = TextOverflow.Ellipsis)
            @Composable fun Action(@DrawableRes icon: Int, text: String, action: () -> Unit) = Row(
                Modifier.fillMaxWidth().clickable { chosen = null; action() }.padding(horizontal = 24.dp, vertical = 16.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) { Symbol(icon); Spacer(Modifier.width(20.dp)); Text(text, style = MaterialTheme.typography.bodyLarge) }
            if (file.isFile) {
                Action(R.drawable.sym_download, "Download") { MacDownloads.start(context, file) }
                Action(R.drawable.sym_open_in_new, "Open with…") { start(Intent.createChooser(viewing(context, file, Intent.ACTION_VIEW), file.name)) }
                if (file.writable) Action(R.drawable.sym_edit, "Edit with…") { start(Intent.createChooser(viewing(context, file, Intent.ACTION_EDIT), file.name)) }
                Action(R.drawable.sym_share, "Share") {
                    val uri = MacDocuments.uri(context, file)
                    val send = Intent(Intent.ACTION_SEND).setType(file.mime).putExtra(Intent.EXTRA_STREAM, uri).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    send.clipData = android.content.ClipData.newRawUri(file.name, uri)
                    start(Intent.createChooser(send, file.name))
                }
            }
            if (file.writable) {
                Action(R.drawable.sym_edit, "Rename") { rename = file }
                Action(R.drawable.sym_delete, "Move to Trash") { trash = file }
            }
            Spacer(Modifier.height(24.dp))
        }
    }
    rename?.let { file -> NameDialog("Rename", file.name, "Rename", { rename = null }) { name -> change { MacFiles.move(context, file.path, name = name) } } }
    trash?.let { file ->
        ConfirmDialog("Move to the Mac's Trash?", "You can put ${file.name} back from the Trash on your Mac.", "Move to Trash",
            onDismiss = { trash = null }, onConfirm = { change { MacFiles.trash(context, file.path) } })
    }
    if (newFolder && folder != null) NameDialog("New folder", "", "Create", { newFolder = false }) { name -> change { MacFiles.makeFolder(context, folder, name) } }
}

/** The app that opens it can save changes too; they go to the Mac. */
private fun viewing(context: Context, file: MacFile, action: String) = Intent(action).setDataAndType(MacDocuments.uri(context, file), file.mime)
    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or if (file.writable) Intent.FLAG_GRANT_WRITE_URI_PERMISSION else 0)

private fun add(context: Context, folder: String, uri: Uri) {
    val resolver = context.contentResolver
    val name = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { if (it.moveToFirst()) it.getString(0) else null }
    val input = resolver.openInputStream(uri) ?: throw java.io.IOException("That file can't be read")
    input.use { MacEdits.add(context, folder, FileReceiver.safeName(name ?: uri.lastPathSegment ?: "File"), it) }
}

@Composable
private fun Note(text: String) = Box(Modifier.padding(horizontal = 32.dp, vertical = 12.dp)) { Detail(text) }

@Composable
private fun Problem(problem: Shown.Problem, onRetry: () -> Unit) = Column(Modifier.padding(24.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
    val (title, text) = when (problem.code) {
        "ask" -> "Allow it on your Mac" to "A window on your Mac asks whether this phone can open its files. Click Allow there."
        "off" -> "Turned off on your Mac" to "On your Mac, open DroidDrop's settings, choose Phone, and turn on \"Let the phone open this Mac's files\"."
        else -> "Can't open this" to problem.text
    }
    Text(title, style = MaterialTheme.typography.titleLarge)
    Detail(text)
    BigButton("Try again", enabled = true, onClick = onRetry)
}

@Composable
private fun FileRow(file: MacFile, shape: RoundedCornerShape, downloading: Int?, onClick: () -> Unit, onMore: (() -> Unit)?) {
    val context = LocalContext.current
    val picture by produceState(Thumbnails.known(file), file.path, file.rev) { if (value == null && file.hasPicture) value = Thumbnails.load(context, file) }
    Surface(Modifier.fillMaxWidth(), shape = shape, color = MaterialTheme.colorScheme.surfaceContainerHigh) {
        Row(Modifier.clickable(onClick = onClick).heightIn(min = 64.dp).padding(start = 20.dp, end = 8.dp, top = 8.dp, bottom = 8.dp),
            verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.size(40.dp), contentAlignment = Alignment.Center) {
                picture?.let { Image(it, contentDescription = null, Modifier.fillMaxSize().clip(RoundedCornerShape(8.dp)), contentScale = ContentScale.Crop) }
                    ?: Symbol(symbol(file), if (file.isFolder) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Spacer(Modifier.width(16.dp))
            Column(Modifier.weight(1f)) {
                Text(file.name, style = MaterialTheme.typography.bodyLarge, maxLines = 2, overflow = TextOverflow.Ellipsis)
                if (downloading != null) {
                    Spacer(Modifier.height(6.dp))
                    LinearProgressIndicator(progress = { downloading / 100f }, Modifier.fillMaxWidth())
                } else detail(context, file)?.let { Detail(it) }
            }
            if (onMore != null) IconButton(onClick = onMore) { Icon(painterResource(R.drawable.sym_more_vert), "More about ${file.name}", Modifier.size(24.dp)) }
            else Spacer(Modifier.width(12.dp))
        }
    }
}

@DrawableRes
private fun symbol(file: MacFile): Int = when {
    file.path == "home" -> R.drawable.sym_home
    file.path == "icloud" -> R.drawable.sym_cloud
    '/' !in file.path -> R.drawable.sym_hard_drive
    file.isFolder -> R.drawable.sym_folder
    file.isFile -> R.drawable.sym_draft
    else -> R.drawable.sym_deployed_code
}

private fun detail(context: Context, file: MacFile): String? {
    if (file.modified <= 0) return null
    val date = DateUtils.formatDateTime(context, file.modified, DateUtils.FORMAT_SHOW_DATE or DateUtils.FORMAT_ABBREV_MONTH)
    return if (file.isFile) "${Formatter.formatShortFileSize(context, file.size)} · $date" else date
}

@Composable
private fun NameDialog(title: String, name: String, action: String, onDismiss: () -> Unit, onName: (String) -> Unit) {
    // Without the ending, so typing keeps it.
    var text by remember { mutableStateOf(TextFieldValue(name, TextRange(0, name.lastIndexOf('.').takeIf { it > 0 } ?: name.length))) }
    val good = text.text.trim().let { it.isNotEmpty() && !it.startsWith('.') && '/' !in it && it != name }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = { OutlinedTextField(text, { text = it }, singleLine = true, label = { Text("Name") }) },
        confirmButton = { TextButton(enabled = good, onClick = { onDismiss(); onName(text.text.trim()) }) { Text(action) } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}
