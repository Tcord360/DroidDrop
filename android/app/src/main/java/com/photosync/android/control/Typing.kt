package com.photosync.android.control

import android.content.Context
import android.view.HapticFeedbackConstants
import android.view.View
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView

private class Key(val label: String, val name: String, val spoken: String)

private val keys = listOf(
    Key("esc", "escape", "Escape"), Key("tab", "tab", "Tab"),
    Key("←", "left", "Left"), Key("↑", "up", "Up"), Key("↓", "down", "Down"), Key("→", "right", "Right"),
    Key("⌫", "delete", "Delete"), Key("⏎", "return", "Return"),
)
private val modifiers = listOf(Key("⌘", "cmd", "Command"), Key("⌥", "alt", "Option"), Key("⌃", "ctrl", "Control"), Key("⇧", "shift", "Shift"))

/** The phone's keyboard plus the keys it lacks, for the Mac. A modifier stays on until the next key. */
class Typing(context: Context) {
    internal var held by mutableStateOf(setOf<String>())
    private val keyboard = MacKeyboard(context)
    internal val field get() = keyboard.field

    init {
        keyboard.onText = { change ->
            if (held.isNotEmpty() && change.text.isNotEmpty()) {
                key(change.text.take(1))
            } else {
                repeat(change.backspaces) { MacControl.key("delete") }
                if (change.text.isNotEmpty()) MacControl.text(change.text)
            }
        }
        keyboard.onDelete = { MacControl.key("delete", held); held = emptySet() }
    }

    internal fun key(name: String) {
        keyboard.startOver()
        MacControl.key(name, held)
        held = emptySet()
    }

    internal fun toggle(modifier: String) { held = if (modifier in held) held - modifier else held + modifier }

    /** The Mac's cursor may have moved. */
    fun startOver() = keyboard.startOver()
    fun toggleKeyboard() = keyboard.toggle()
}

@Composable
fun rememberTyping(): Typing { val view = LocalView.current; return remember { Typing(view.context) } }

/** Has the focus for the phone's keyboard. What's typed shows up on the Mac, not here. */
@Composable
fun TypingField(typing: Typing) = AndroidView({ typing.field }, Modifier.size(1.dp))

@Composable
fun KeyRow(typing: Typing, modifier: Modifier = Modifier) {
    val view = LocalView.current
    Row(modifier.fillMaxWidth().horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        modifiers.forEach { k -> KeyCap(k, on = k.name in typing.held) { typing.toggle(k.name) } }
        keys.forEach { k -> KeyCap(k) { view.tick(); typing.key(k.name) } }
    }
}

private fun View.tick() = performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)

@Composable
private fun KeyCap(key: Key, on: Boolean = false, onClick: () -> Unit) = Surface(
    onClick = onClick, Modifier.height(48.dp).widthIn(min = 52.dp).semantics { contentDescription = key.spoken },
    shape = RoundedCornerShape(12.dp),
    color = if (on) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.surfaceContainerHigh,
) { Box(Modifier.padding(horizontal = 12.dp), contentAlignment = Alignment.Center) { Text(key.label, style = MaterialTheme.typography.titleMedium) } }
