package com.photosync.android.link

import androidx.annotation.DrawableRes
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.dp
import com.photosync.android.R
import com.photosync.android.ui.*
import kotlinx.coroutines.delay

/** The paired Mac at the top of its tab: what it is, and what's in it. [info] is null until the Mac has told. */
@Composable
fun MacDetails(name: String, info: MacInfo?, connected: Boolean, action: @Composable () -> Unit) {
    // A Mac with an older DroidDrop never answers.
    var silent by remember { mutableStateOf(false) }
    LaunchedEffect(connected, info == null) { silent = false; if (connected && info == null) { delay(4_000); silent = true } }

    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Tile {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Surface(Modifier.size(64.dp), shape = CircleShape, color = MaterialTheme.colorScheme.primary) {
                    Box(contentAlignment = Alignment.Center) {
                        Icon(painterResource(if (info?.isLaptop != false) R.drawable.sym_laptop_mac else R.drawable.sym_desktop_mac),
                            contentDescription = null, Modifier.size(32.dp))
                    }
                }
                Spacer(Modifier.width(20.dp))
                Column(Modifier.weight(1f)) {
                    Text(name, style = MaterialTheme.typography.headlineSmall)
                    info?.model?.let { Detail(it) }
                    if (silent) Detail("Update DroidDrop on your Mac to see its details here.")
                }
            }
        }
        action()
        if (info == null) return@Column

        val facts = buildList {
            info.chip?.let { add(Fact(R.drawable.sym_memory, "Chip", it)) }
            info.memory?.let { add(Fact(R.drawable.sym_memory_alt, "Memory", it)) }
            info.screens.forEach { add(Fact(R.drawable.sym_aspect_ratio, it.name, it.size, it.pixels.ifEmpty { null })) }
            info.system?.let { add(Fact(R.drawable.sym_settings, "System", it)) }
        }
        // Two next to each other; the last one takes the whole width when it's alone.
        facts.chunked(2).forEach { pair ->
            Row(Modifier.height(IntrinsicSize.Min), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                pair.forEach { FactTile(it, Modifier.weight(1f).fillMaxHeight()) }
            }
        }
        if (info.disk > 0) Tile {
            Label(R.drawable.sym_hard_drive, "Storage")
            Spacer(Modifier.height(12.dp))
            Text("${MacInfo.size(info.free)} free of ${MacInfo.size(info.disk)}", style = MaterialTheme.typography.titleLarge)
            Spacer(Modifier.height(12.dp))
            LinearProgressIndicator(progress = { (info.disk - info.free) / info.disk.toFloat() }, Modifier.fillMaxWidth().height(8.dp), drawStopIndicator = {})
        }
    }
}

private class Fact(@DrawableRes val icon: Int, val label: String, val value: String, val detail: String? = null)

@Composable
private fun FactTile(fact: Fact, modifier: Modifier) = Tile(modifier) {
    Label(fact.icon, fact.label)
    Spacer(Modifier.height(12.dp))
    Text(fact.value, style = MaterialTheme.typography.titleLarge)
    if (fact.detail != null) Detail(fact.detail)
}

@Composable
private fun Label(@DrawableRes icon: Int, text: String) = Row(verticalAlignment = Alignment.CenterVertically) {
    Icon(painterResource(icon), contentDescription = null, Modifier.size(20.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
    Spacer(Modifier.width(8.dp))
    Text(text, style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
}

@Composable
private fun Tile(modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) = Surface(
    modifier.fillMaxWidth(), shape = RoundedCornerShape(24.dp), color = MaterialTheme.colorScheme.surfaceContainerHigh,
) { Column(Modifier.padding(20.dp), content = content) }
