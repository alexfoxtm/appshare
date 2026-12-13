package sill.android

import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Shapes
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import sill.android.kit.composeStyle
import sill.protocol.DesignTokens as D

private val viewerShapes = Shapes(
    extraSmall = RoundedCornerShape(D.Layout.CONTROL_RADIUS_DP.dp),
    small = RoundedCornerShape(D.Layout.CONTROL_RADIUS_DP.dp),
    medium = RoundedCornerShape(D.Layout.CARD_RADIUS_DP.dp),
    large = RoundedCornerShape(D.Radius.LG_DP.dp),
    extraLarge = RoundedCornerShape(D.Radius.LG_DP.dp),
)

private val viewerTypography = Typography(
    titleLarge = GalaxyType.SCREEN_TITLE.composeStyle(D.Neutral.TEXT).copy(color = Color.Unspecified),
    titleMedium = GalaxyType.TITLE.composeStyle(D.Neutral.TEXT).copy(color = Color.Unspecified),
    bodyLarge = GalaxyType.BODY.composeStyle(D.Neutral.TEXT).copy(color = Color.Unspecified),
    bodyMedium = GalaxyType.CALLOUT.composeStyle(D.Neutral.TEXT).copy(color = Color.Unspecified),
    labelLarge = GalaxyType.CALLOUT.composeStyle(D.Neutral.TEXT).copy(color = Color.Unspecified),
    labelSmall = GalaxyType.BAR_LABEL.composeStyle(D.Neutral.TEXT).copy(color = Color.Unspecified),
)

@Composable
internal fun ViewerMaterialTheme(palette: D.Palette, content: @Composable () -> Unit) {
    val base = if (palette == D.Palette.light) lightColorScheme() else darkColorScheme()
    val lagoon = palette == D.Palette.custom
    val primary = Color(if (lagoon) palette.actionPrimaryPressed else palette.actionPrimary)
    val onPrimary = Color(if (lagoon) palette.bgCanvas else palette.textOnAction)
    MaterialTheme(
        colorScheme = base.copy(
            primary = primary,
            onPrimary = onPrimary,
            surfaceTint = primary,
            secondaryContainer = Color(palette.bgBrandSubtle),
            onSecondaryContainer = Color(palette.textBrand),
            background = Color(palette.bgCanvas),
            onBackground = Color(palette.textPrimary),
            surface = Color(palette.bgSurface),
            onSurface = Color(palette.textPrimary),
            onSurfaceVariant = Color(palette.textSecondary),
            surfaceVariant = Color(palette.bgControl),
            surfaceContainerLowest = Color(palette.bgCanvas),
            surfaceContainerLow = Color(palette.bgSurface),
            surfaceContainer = Color(palette.bgSurface),
            surfaceContainerHigh = Color(palette.bgControl),
            surfaceContainerHighest = Color(palette.bgControlOpen),
            outline = Color(palette.borderPrimary),
            outlineVariant = Color(palette.borderSecondary),
            error = Color(palette.textError),
        ),
        typography = viewerTypography,
        shapes = viewerShapes,
        content = content,
    )
}
