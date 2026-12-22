package com.photosync.android.link

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import androidx.core.graphics.drawable.toBitmap
import com.photosync.android.R
import com.photosync.android.ui.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** Which apps' notifications go to the Mac. */
class NoteAppsActivity : ComponentActivity() {
    /** Counts the times this came to the front: the Mac can change the choice too. */
    private var shown by mutableIntStateOf(0)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent { DroidDropTheme { NoteAppsScreen(shown, onClose = ::finish) } }
    }

    override fun onStart() { super.onStart(); shown++ }
    override fun onStop() { LinkService.appsChanged(); super.onStop() }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun NoteAppsScreen(shown: Int, onClose: () -> Unit) {
    val context = LocalContext.current
    var choice by remember(shown) { mutableStateOf(LinkPrefs(context).noteChoice) }
    val apps by produceState<List<NoteApp>?>(null, shown) { value = withContext(Dispatchers.IO) { NoteApps.list(context) } }
    var search by remember { mutableStateOf("") }
    val all = apps.orEmpty()
    val found = if (search.isBlank()) all else all.filter { it.name.contains(search.trim(), ignoreCase = true) }
    val allOn = all.all { choice.sends(it.pkg) }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Notifications") },
                navigationIcon = { IconButton(onClick = onClose) { Icon(painterResource(R.drawable.sym_arrow_back), "Close", Modifier.size(24.dp)) } },
                actions = {
                    if (apps != null) TextButton(onClick = { choice = NoteApps.change(context) { NoteChoice.all(!allOn) } }) {
                        Text(if (allOn) "Deselect all" else "Select all")
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = MaterialTheme.colorScheme.background),
            )
        },
    ) { inner ->
        LazyColumn(
            Modifier.fillMaxSize().padding(inner).consumeWindowInsets(inner).imePadding(),
            contentPadding = PaddingValues(start = 16.dp, end = 16.dp, bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            item {
                Column(Modifier.padding(bottom = 14.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Detail("Choose which apps show their notifications on your Mac. Newly installed apps follow the last Select all or Deselect all.")
                    OutlinedTextField(search, { search = it }, Modifier.fillMaxWidth(), label = { Text("Search apps") }, singleLine = true,
                        shape = RoundedCornerShape(16.dp))
                    if (apps == null) Searching("Looking up your apps…")
                }
            }
            itemsIndexed(found, key = { _, app -> app.pkg }) { i, app ->
                val top = if (i == 0) 24.dp else 4.dp
                val bottom = if (i == found.lastIndex) 24.dp else 4.dp
                AppRow(app, choice.sends(app.pkg), RoundedCornerShape(top, top, bottom, bottom)) { on ->
                    choice = NoteApps.change(context) { it.with(app.pkg, on) }
                }
            }
        }
    }
}

@Composable
private fun AppRow(app: NoteApp, on: Boolean, shape: RoundedCornerShape, onChange: (Boolean) -> Unit) {
    val context = LocalContext.current
    val icon by produceState<ImageBitmap?>(null, app.pkg) {
        value = withContext(Dispatchers.IO) { runCatching { context.packageManager.getApplicationIcon(app.pkg).toBitmap(96, 96).asImageBitmap() }.getOrNull() }
    }
    Surface(Modifier.fillMaxWidth(), shape = shape, color = MaterialTheme.colorScheme.surfaceContainerHigh) {
        Row(
            Modifier.toggleable(value = on, role = Role.Switch, onValueChange = onChange).heightIn(min = 64.dp).padding(horizontal = 20.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(Modifier.size(36.dp)) { icon?.let { Image(it, contentDescription = null, Modifier.fillMaxSize()) } }
            Spacer(Modifier.width(16.dp))
            Text(app.name, Modifier.weight(1f), style = MaterialTheme.typography.bodyLarge)
            Spacer(Modifier.width(16.dp))
            Switch(checked = on, onCheckedChange = null)
        }
    }
}
