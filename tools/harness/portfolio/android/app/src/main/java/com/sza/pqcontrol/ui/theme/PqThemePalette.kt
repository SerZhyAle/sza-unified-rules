package com.sza.pqcontrol.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.sza.pqcontrol.data.prefs.ThemeMode
import com.sza.pqcontrol.data.prefs.UiSizeProfile

/**
 * Semantic color role table aligned with APP-STYLE section 4.
 * Light and dark values are paired so live theme changes reach every surface immediately.
 */
@Immutable
data class PqColorPalette(
    val surfaceWindow: Color,
    val surfaceRaised: Color,
    val surfaceSunken: Color,
    val surfaceSelected: Color,
    val surfaceAlternate: Color,
    val control: Color,
    val controlHover: Color,
    val controlPressed: Color,
    val border: Color,
    val textPrimary: Color,
    val textMuted: Color,
    val textDisabled: Color,
    val accent: Color,
    val accentHover: Color,
    val accentInk: Color,
    val link: Color,
    val info: Color,
    val danger: Color,
    val dangerInk: Color,
    val warning: Color,
    val warningInk: Color,
    val success: Color,
    val successInk: Color,
)

val PqLightPalette = PqColorPalette(
    surfaceWindow = Color(0xFFFFFFFF),
    surfaceRaised = Color(0xFFF8F9FA),
    surfaceSunken = Color(0xFFF0F3F6),
    surfaceSelected = Color(0xFFCCE4FF),
    surfaceAlternate = Color(0xFFF9FAFC),
    control = Color(0xFFF3F4F6),
    controlHover = Color(0xFFE5E7EB),
    controlPressed = Color(0xFFD1D5DB),
    border = Color(0xFFDADEE5),
    textPrimary = Color(0xFF1B1F24),
    textMuted = Color(0xFF57606A),
    textDisabled = Color(0xFF8C959F),
    accent = Color(0xFF0969DA),
    accentHover = Color(0xFF0354B4),
    accentInk = Color(0xFFFFFFFF),
    link = Color(0xFF0969DA),
    info = Color(0xFF0969DA),
    danger = Color(0xFFCF222E),
    dangerInk = Color(0xFFFFFFFF),
    warning = Color(0xFF9A6700),
    warningInk = Color(0xFFFFFFFF),
    success = Color(0xFF1A7F37),
    successInk = Color(0xFFFFFFFF),
)

val PqDarkPalette = PqColorPalette(
    surfaceWindow = Color(0xFF12151A),
    surfaceRaised = Color(0xFF1A1F26),
    surfaceSunken = Color(0xFF21262D),
    surfaceSelected = Color(0xFF293E5E),
    surfaceAlternate = Color(0xFF181D24),
    control = Color(0xFF21262D),
    controlHover = Color(0xFF30363D),
    controlPressed = Color(0xFF404852),
    border = Color(0xFF30363D),
    textPrimary = Color(0xFFF0F6FC),
    textMuted = Color(0xFF9BA4AE),
    textDisabled = Color(0xFF86909C),
    accent = Color(0xFF1F6FEB),
    accentHover = Color(0xFF388BFD),
    accentInk = Color(0xFFFFFFFF),
    link = Color(0xFF58A6FF),
    info = Color(0xFF58A6FF),
    danger = Color(0xFFF85149),
    dangerInk = Color(0xFF12151A),
    warning = Color(0xFFD29922),
    warningInk = Color(0xFF12151A),
    success = Color(0xFF2EA043),
    successInk = Color(0xFF12151A),
)

/**
 * Stable touch sizing metrics aligned with BUTTONS section 3 and UI-SIZING profiles.
 */
@Immutable
data class PqSizeMetrics(
    val minTouchHeight: Dp,
    val horizontalPadding: Dp,
    val glyphSize: Dp,
    val glyphGap: Dp,
    val cornerRadius: Dp,
    val borderWidth: Dp,
    val buttonGap: Dp,
    val groupGap: Dp,
)

fun metricsFor(profile: UiSizeProfile): PqSizeMetrics = when (profile) {
    UiSizeProfile.COMPACT -> PqSizeMetrics(
        minTouchHeight = 40.dp,
        horizontalPadding = 12.dp,
        glyphSize = 18.dp,
        glyphGap = 6.dp,
        cornerRadius = 4.dp,
        borderWidth = 1.dp,
        buttonGap = 6.dp,
        groupGap = 12.dp,
    )

    UiSizeProfile.ORDINARY -> PqSizeMetrics(
        minTouchHeight = 48.dp,
        horizontalPadding = 16.dp,
        glyphSize = 20.dp,
        glyphGap = 8.dp,
        cornerRadius = 4.dp,
        borderWidth = 1.dp,
        buttonGap = 8.dp,
        groupGap = 16.dp,
    )

    UiSizeProfile.LARGE -> PqSizeMetrics(
        minTouchHeight = 56.dp,
        horizontalPadding = 20.dp,
        glyphSize = 24.dp,
        glyphGap = 10.dp,
        cornerRadius = 4.dp,
        borderWidth = 1.dp,
        buttonGap = 10.dp,
        groupGap = 20.dp,
    )
}

val LocalPqPalette = staticCompositionLocalOf { PqLightPalette }
val LocalPqMetrics = staticCompositionLocalOf { metricsFor(UiSizeProfile.ORDINARY) }

private fun PqColorPalette.toMaterialColorScheme(isDark: Boolean) = if (isDark) {
    darkColorScheme(
        primary = accent,
        onPrimary = accentInk,
        secondary = info,
        onSecondary = textPrimary,
        background = surfaceWindow,
        onBackground = textPrimary,
        surface = surfaceRaised,
        onSurface = textPrimary,
        surfaceVariant = surfaceSunken,
        onSurfaceVariant = textMuted,
        outline = border,
        error = danger,
        onError = dangerInk,
    )
} else {
    lightColorScheme(
        primary = accent,
        onPrimary = accentInk,
        secondary = info,
        onSecondary = accentInk,
        background = surfaceWindow,
        onBackground = textPrimary,
        surface = surfaceRaised,
        onSurface = textPrimary,
        surfaceVariant = surfaceSunken,
        onSurfaceVariant = textMuted,
        outline = border,
        error = danger,
        onError = dangerInk,
    )
}

@Composable
fun PqControlTheme(
    themeMode: ThemeMode = ThemeMode.SYSTEM,
    sizeProfile: UiSizeProfile = UiSizeProfile.ORDINARY,
    content: @Composable () -> Unit,
) {
    val useDark = when (themeMode) {
        ThemeMode.SYSTEM -> isSystemInDarkTheme()
        ThemeMode.LIGHT -> false
        ThemeMode.DARK -> true
    }
    val palette = if (useDark) PqDarkPalette else PqLightPalette
    val metrics = metricsFor(sizeProfile)

    CompositionLocalProvider(
        LocalPqPalette provides palette,
        LocalPqMetrics provides metrics,
    ) {
        MaterialTheme(
            colorScheme = palette.toMaterialColorScheme(useDark),
            content = content,
        )
    }
}
