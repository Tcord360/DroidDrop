package com.photosync.android.link

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import com.photosync.android.R
import com.photosync.android.ui.*

/** Which of the Mac's apps show their notifications here. The Mac keeps the choice. */
class MacNoteAppsActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent { DroidDropTheme { MacNoteAppsScreen(onClose = ::finish) } }
    }
}

/** An app on the Mac, as "mac-apps" lists it. */
data class MacApp(val id: String, val name: String, val on: Boolean)

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun MacNoteAppsScreen(onClose: () -> Unit) {
    val state by LinkService.state.collectAsState()
    val apps by LinkService.macApps.collectAsState()
    var search by remember { mutableStateOf("") }
    LaunchedEffect(state.connected) { if (state.connected) LinkService.askForMacApps() }
    val all = apps.orEmpty()
    val found = if (search.isBlank()) all else all.filter { it.name.contains(search.trim(), ignoreCase = true) }
    val allOn = all.all { it.on }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Mac apps") },
                navigationIcon = { IconButton(onClick = onClose) { Icon(painterResource(R.drawable.sym_arrow_back), "Close", Modifier.size(24.dp)) } },
                actions = {
                    if (apps != null && state.connected) TextButton(onClick = { LinkService.setMacApp(null, !allOn) }) {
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
                    Detail("Choose which of your Mac's apps show their notifications here. An app that's missing shows up once it has sent one. New ones follow the last Select all or Deselect all.")
                    OutlinedTextField(search, { search = it }, Modifier.fillMaxWidth(), label = { Text("Search apps") }, singleLine = true,
                        shape = RoundedCornerShape(16.dp))
                    if (!state.connected) Detail("Your Mac isn't connected right now.")
                    else if (apps == null) Searching("Asking your Mac…")
                }
            }
            itemsIndexed(found, key = { _, app -> app.id }) { i, app ->
                val top = if (i == 0) 24.dp else 4.dp
                val bottom = if (i == found.lastIndex) 24.dp else 4.dp
                Surface(Modifier.fillMaxWidth(), shape = RoundedCornerShape(top, top, bottom, bottom), color = MaterialTheme.colorScheme.surfaceContainerHigh) {
                    Row(
                        Modifier.toggleable(value = app.on, enabled = state.connected, role = Role.Switch) { LinkService.setMacApp(app.id, it) }
                            .heightIn(min = 64.dp).padding(horizontal = 20.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(app.name, Modifier.weight(1f), style = MaterialTheme.typography.bodyLarge)
                        Spacer(Modifier.width(16.dp))
                        Switch(checked = app.on, onCheckedChange = null, enabled = state.connected)
                    }
                }
            }
        }
    }
}
