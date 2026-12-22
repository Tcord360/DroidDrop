package com.photosync.android.ui

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color

private fun grey(level: Int) = Color(level, level, level)

private val Dark = darkColorScheme(
    primary = grey(0xE8), onPrimary = grey(0x1A), primaryContainer = grey(0x3A), onPrimaryContainer = grey(0xF0),
    inversePrimary = grey(0x3A),
    secondary = grey(0xC8), onSecondary = grey(0x26), secondaryContainer = grey(0x3A), onSecondaryContainer = grey(0xEC),
    tertiary = grey(0xB4), onTertiary = grey(0x20), tertiaryContainer = grey(0x33), onTertiaryContainer = grey(0xE4),
    background = grey(0x00), onBackground = grey(0xEC), surface = grey(0x00), onSurface = grey(0xEC),
    surfaceVariant = grey(0x33), onSurfaceVariant = grey(0xAE), surfaceTint = grey(0xE8),
    inverseSurface = grey(0xE8), inverseOnSurface = grey(0x1C),
    outline = grey(0x82), outlineVariant = grey(0x3C), scrim = grey(0x00),
    surfaceDim = grey(0x00), surfaceBright = grey(0x36),
    surfaceContainerLowest = grey(0x00), surfaceContainerLow = grey(0x12), surfaceContainer = grey(0x14),
    surfaceContainerHigh = grey(0x1E), surfaceContainerHighest = grey(0x30),
    error = Color(0xFFFF8A80), onError = Color(0xFF3B0A07),
)

private val Light = lightColorScheme(
    primary = grey(0x1C), onPrimary = grey(0xFF), primaryContainer = grey(0xD8), onPrimaryContainer = grey(0x1C),
    inversePrimary = grey(0xD0),
    secondary = grey(0x4A), onSecondary = grey(0xFF), secondaryContainer = grey(0xD8), onSecondaryContainer = grey(0x1C),
    tertiary = grey(0x5C), onTertiary = grey(0xFF), tertiaryContainer = grey(0xE0), onTertiaryContainer = grey(0x20),
    background = grey(0xF1), onBackground = grey(0x1A), surface = grey(0xF1), onSurface = grey(0x1A),
    surfaceVariant = grey(0xE0), onSurfaceVariant = grey(0x55), surfaceTint = grey(0x1C),
    inverseSurface = grey(0x2E), inverseOnSurface = grey(0xF2),
    outline = grey(0x76), outlineVariant = grey(0xC8), scrim = grey(0x00),
    surfaceDim = grey(0xDA), surfaceBright = grey(0xFF),
    surfaceContainerLowest = grey(0xFF), surfaceContainerLow = grey(0xF6), surfaceContainer = grey(0xE9),
    surfaceContainerHigh = grey(0xFF), surfaceContainerHighest = grey(0xE0),
)

/** Material You's shapes and parts in fixed greys. It follows the phone's dark setting, not its wallpaper. */
@Composable
fun DroidDropTheme(content: @Composable () -> Unit) =
    MaterialTheme(colorScheme = if (isSystemInDarkTheme()) Dark else Light, content = content)
