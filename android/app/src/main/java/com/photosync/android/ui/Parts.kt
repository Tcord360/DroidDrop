package com.photosync.android.ui

import androidx.annotation.DrawableRes
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.photosync.android.R

/** Rows that belong together: round on the outside, with a thin gap between the rows, like Android's own Settings. */
@Composable
fun Group(title: String? = null, content: @Composable ColumnScope.() -> Unit) {
    Column(Modifier.fillMaxWidth()) {
        if (title != null) Text(
            title, Modifier.padding(start = 16.dp, bottom = 8.dp).semantics { heading() },
            style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(24.dp)), verticalArrangement = Arrangement.spacedBy(2.dp), content = content)
    }
}

@Composable
private fun Segment(modifier: Modifier = Modifier, content: @Composable () -> Unit) = Surface(
    Modifier.fillMaxWidth(), shape = RoundedCornerShape(4.dp), color = MaterialTheme.colorScheme.surfaceContainerHigh,
) { Box(modifier) { content() } }

/** A part of a group with its own layout. */
@Composable
fun Block(content: @Composable ColumnScope.() -> Unit) = Segment {
    Column(Modifier.fillMaxWidth().padding(20.dp), verticalArrangement = Arrangement.spacedBy(12.dp), content = content)
}

@Composable
fun Symbol(@DrawableRes icon: Int, tint: Color = MaterialTheme.colorScheme.onSurfaceVariant) =
    Icon(painterResource(icon), contentDescription = null, Modifier.size(24.dp), tint = tint)

@Composable
private fun RowContent(@DrawableRes icon: Int, title: String, detail: String?, trailing: (@Composable () -> Unit)?) = Row(
    Modifier.fillMaxWidth().heightIn(min = 72.dp).padding(horizontal = 20.dp, vertical = 14.dp),
    verticalAlignment = Alignment.CenterVertically,
) {
    Symbol(icon)
    Spacer(Modifier.width(20.dp))
    Column(Modifier.weight(1f)) {
        Text(title, style = MaterialTheme.typography.bodyLarge)
        if (detail != null) Detail(detail)
    }
    if (trailing != null) { Spacer(Modifier.width(16.dp)); trailing() }
}

@Composable
fun Item(@DrawableRes icon: Int, title: String, detail: String? = null, onClick: (() -> Unit)? = null, trailing: (@Composable () -> Unit)? = null) =
    Segment(if (onClick != null) Modifier.clickable(role = Role.Button, onClick = onClick) else Modifier) { RowContent(icon, title, detail, trailing) }

/** The whole row is tappable, not just the switch. */
@Composable
fun SwitchItem(@DrawableRes icon: Int, title: String, detail: String? = null, checked: Boolean, onChange: (Boolean) -> Unit) =
    Segment(Modifier.toggleable(value = checked, role = Role.Switch, onValueChange = onChange)) {
        RowContent(icon, title, detail) {
            Switch(checked = checked, onCheckedChange = null, thumbContent = if (!checked) null else ({
                Icon(painterResource(R.drawable.sym_check), contentDescription = null, Modifier.size(SwitchDefaults.IconSize))
            }))
        }
    }

@Composable
fun Detail(text: String, error: Boolean = false) = Text(
    text, style = MaterialTheme.typography.bodyMedium,
    color = if (error) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant,
)

/** The one main thing to do on a screen. */
@Composable
fun BigButton(text: String, @DrawableRes icon: Int? = null, enabled: Boolean = true, tonal: Boolean = false, onClick: () -> Unit) {
    val colors = if (tonal) ButtonDefaults.filledTonalButtonColors() else ButtonDefaults.buttonColors()
    Button(onClick, Modifier.fillMaxWidth().height(56.dp), enabled = enabled, colors = colors) {
        if (icon != null) { Icon(painterResource(icon), contentDescription = null, Modifier.size(20.dp)); Spacer(Modifier.width(8.dp)) }
        Text(text, style = MaterialTheme.typography.titleMedium)
    }
}

@Composable
fun Searching(text: String) = Row(verticalAlignment = Alignment.CenterVertically) {
    CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
    Spacer(Modifier.width(12.dp))
    Detail(text)
}

data class Choice<T>(val value: T, val label: String, val detail: String? = null)

@Composable
fun <T> ChoiceDialog(title: String, choices: List<Choice<T>>, selected: T, onDismiss: () -> Unit, onPick: (T) -> Unit) = AlertDialog(
    onDismissRequest = onDismiss,
    title = { Text(title) },
    text = {
        Column(Modifier.verticalScroll(rememberScrollState()).selectableGroup()) {
            choices.forEach { c ->
                Row(
                    Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp))
                        .selectable(selected = c.value == selected, role = Role.RadioButton) { onPick(c.value) }
                        .padding(vertical = 12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    RadioButton(selected = c.value == selected, onClick = null)
                    Spacer(Modifier.width(16.dp))
                    Column {
                        Text(c.label, style = MaterialTheme.typography.bodyLarge, color = MaterialTheme.colorScheme.onSurface)
                        if (c.detail != null) Detail(c.detail)
                    }
                }
            }
        }
    },
    confirmButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
)

@Composable
fun ConfirmDialog(title: String, text: String, action: String, onDismiss: () -> Unit, onConfirm: () -> Unit) = AlertDialog(
    onDismissRequest = onDismiss,
    title = { Text(title) },
    text = { Text(text) },
    confirmButton = { TextButton(onClick = { onDismiss(); onConfirm() }) { Text(action) } },
    dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
)

/** The code both screens show while pairing. [waiting] is what to do once it's confirmed here. */
@Composable
fun CodeDialog(name: String, code: String, waiting: String?, onAnswer: (Boolean) -> Unit) = AlertDialog(
    onDismissRequest = {},
    title = { Text("Does $name show this code?") },
    text = {
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("${code.take(3)} ${code.drop(3)}", style = MaterialTheme.typography.displaySmall,
                fontWeight = FontWeight.Medium, color = MaterialTheme.colorScheme.onSurface)
            if (waiting != null) Text(waiting)
        }
    },
    confirmButton = { TextButton(enabled = waiting == null, onClick = { onAnswer(true) }) { Text("Yes, same code") } },
    dismissButton = { TextButton(enabled = waiting == null, onClick = { onAnswer(false) }) { Text("No") } },
)
