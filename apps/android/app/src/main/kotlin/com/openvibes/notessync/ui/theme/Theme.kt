package com.openvibes.notessync.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp

object NotionColors {
    val LightBackground = Color(0xFFFFFFFF)
    val LightSurface = Color(0xFFF7F6F3)
    val LightSurfaceVariant = Color(0xFFF1F0EC)
    val LightOnSurface = Color(0xFF1F1F1D)
    val LightOnSurfaceVariant = Color(0xFF6B6B66)
    val LightOutline = Color(0xFFE4E3DE)
    val LightAccent = Color(0xFF2E6BE6)
    val LightAccentContainer = Color(0xFFE8F0FE)
    val LightOnAccentContainer = Color(0xFF143C8A)

    val DarkBackground = Color(0xFF191919)
    val DarkSurface = Color(0xFF202020)
    val DarkSurfaceVariant = Color(0xFF2B2B29)
    val DarkOnSurface = Color(0xFFECEBE8)
    val DarkOnSurfaceVariant = Color(0xFF9B9A97)
    val DarkOutline = Color(0xFF333330)
    val DarkAccent = Color(0xFF5B92F7)
    val DarkAccentContainer = Color(0xFF1E3359)
    val DarkOnAccentContainer = Color(0xFFD6E4FF)

    val ConflictBadgeLight = Color(0xFFB35F00)
    val ConflictContainerLight = Color(0xFFFFF3E0)
    val ConflictBadgeDark = Color(0xFFFFB74D)
    val ConflictContainerDark = Color(0xFF3D2B10)

    val ErrorLight = Color(0xFFC93B3B)
    val ErrorDark = Color(0xFFEB5757)
}

private val LightColors = lightColorScheme(
    primary = NotionColors.LightAccent,
    onPrimary = Color.White,
    primaryContainer = NotionColors.LightAccentContainer,
    onPrimaryContainer = NotionColors.LightOnAccentContainer,
    secondary = NotionColors.LightOnSurfaceVariant,
    onSecondary = Color.White,
    secondaryContainer = NotionColors.LightSurfaceVariant,
    onSecondaryContainer = NotionColors.LightOnSurface,
    background = NotionColors.LightBackground,
    onBackground = NotionColors.LightOnSurface,
    surface = NotionColors.LightBackground,
    onSurface = NotionColors.LightOnSurface,
    surfaceVariant = NotionColors.LightSurfaceVariant,
    onSurfaceVariant = NotionColors.LightOnSurfaceVariant,
    surfaceContainerLow = NotionColors.LightSurface,
    surfaceContainer = NotionColors.LightSurface,
    surfaceContainerHigh = NotionColors.LightSurfaceVariant,
    outline = NotionColors.LightOutline,
    outlineVariant = NotionColors.LightOutline,
    error = NotionColors.ErrorLight,
    onError = Color.White,
)

private val DarkColors = darkColorScheme(
    primary = NotionColors.DarkAccent,
    onPrimary = Color(0xFF0A1B3D),
    primaryContainer = NotionColors.DarkAccentContainer,
    onPrimaryContainer = NotionColors.DarkOnAccentContainer,
    secondary = NotionColors.DarkOnSurfaceVariant,
    onSecondary = Color(0xFF191919),
    secondaryContainer = NotionColors.DarkSurfaceVariant,
    onSecondaryContainer = NotionColors.DarkOnSurface,
    background = NotionColors.DarkBackground,
    onBackground = NotionColors.DarkOnSurface,
    surface = NotionColors.DarkBackground,
    onSurface = NotionColors.DarkOnSurface,
    surfaceVariant = NotionColors.DarkSurfaceVariant,
    onSurfaceVariant = NotionColors.DarkOnSurfaceVariant,
    surfaceContainerLow = NotionColors.DarkSurface,
    surfaceContainer = NotionColors.DarkSurface,
    surfaceContainerHigh = NotionColors.DarkSurfaceVariant,
    outline = NotionColors.DarkOutline,
    outlineVariant = NotionColors.DarkOutline,
    error = NotionColors.ErrorDark,
    onError = Color(0xFF2B0B0B),
)

private val NotesTypography = Typography(
    headlineLarge = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.Bold,
        fontSize = 30.sp,
        lineHeight = 36.sp,
        letterSpacing = (-0.5).sp,
    ),
    headlineMedium = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.Bold,
        fontSize = 24.sp,
        lineHeight = 31.sp,
        letterSpacing = (-0.3).sp,
    ),
    headlineSmall = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.SemiBold,
        fontSize = 20.sp,
        lineHeight = 27.sp,
    ),
    titleLarge = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.SemiBold,
        fontSize = 18.sp,
        lineHeight = 25.sp,
    ),
    titleMedium = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.Medium,
        fontSize = 16.sp,
        lineHeight = 23.sp,
    ),
    bodyLarge = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.Normal,
        fontSize = 16.sp,
        lineHeight = 24.sp,
    ),
    bodyMedium = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.Normal,
        fontSize = 14.sp,
        lineHeight = 20.sp,
    ),
    labelMedium = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.Medium,
        fontSize = 12.sp,
        lineHeight = 16.sp,
    ),
)

@Composable
fun NotesSyncTheme(
    darkTheme: Boolean = isSystemInDarkTheme(),
    content: @Composable () -> Unit,
) {
    val colorScheme = if (darkTheme) DarkColors else LightColors
    MaterialTheme(
        colorScheme = colorScheme,
        typography = NotesTypography,
        content = content,
    )
}
