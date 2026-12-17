package sill.android

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import dev.chrisbanes.haze.HazeTint
import dev.chrisbanes.haze.hazeEffect
import sill.protocol.DesignTokens as D

internal data class MirrorToolbarState(
    val canChangeView: Boolean,
    val canScale: Boolean,
    val fill: Boolean,
    val canChooseDisplay: Boolean,
    val controlling: Boolean,
    val trackpad: Boolean,
    val keyboard: Boolean,
    val canChooseSpace: Boolean,
    val controlLabel: Int?,
    val canDisconnect: Boolean = true,
)

@OptIn(ExperimentalMaterial3ExpressiveApi::class)
@Composable
internal fun MirrorToolbar(
    state: MirrorToolbarState,
    onView: () -> Unit,
    onScale: () -> Unit,
    onDisplay: () -> Unit,
    onTrackpad: (Boolean) -> Unit,
    onKeyboard: () -> Unit,
    onSpaces: () -> Unit,
    onControl: () -> Unit,
    onMore: () -> Unit,
    onSettings: () -> Unit,
    onDisconnect: () -> Unit,
) {
    val colors = MaterialTheme.colorScheme
    val shape = MaterialTheme.shapes.large
    val glassTint = HazeTint(colors.surface.copy(alpha = 0.94f))
    HorizontalFloatingToolbar(
        expanded = true,
        modifier = Modifier.fillMaxWidth()
            .clip(shape)
            // SurfaceView video is composed outside Compose, so use Haze's tint fallback.
            .hazeEffect {
                blurEnabled = false
                fallbackTint = glassTint
            }
            .border(D.Layout.HAIRLINE_DP.dp, colors.outline, shape),
        shape = shape,
        colors = FloatingToolbarDefaults.standardFloatingToolbarColors(
            toolbarContainerColor = Color.Transparent,
            toolbarContentColor = colors.onSurface,
        ),
        contentPadding = PaddingValues(D.Space.XS_DP.dp),
        expandedShadowElevation = 0.dp,
    ) {
        Row(
            Modifier.weight(1f, fill = false).horizontalScroll(rememberScrollState()),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (!state.controlling) {
                Text(
                    stringResource(R.string.viewer_mirror_view_only),
                    modifier = Modifier.padding(horizontal = D.Space.SM_DP.dp),
                    style = MaterialTheme.typography.labelLarge,
                    maxLines = 1,
                )
            }
            ToolbarAction(ViewerGlyph.VIEWS, stringResource(R.string.viewer_toolbar_views), state.canChangeView, onView)
            ToolbarAction(
                if (state.fill) ViewerGlyph.FIT else ViewerGlyph.FILL,
                stringResource(if (state.fill) R.string.viewer_mirror_scale_to_fit else R.string.viewer_mirror_scale_to_fill),
                state.canScale, onScale,
            )
            ToolbarAction(ViewerGlyph.MIRROR, stringResource(R.string.viewer_mirror_display), state.canChooseDisplay, onDisplay)
            if (state.controlling) {
                ViewerSegments(
                    listOf(stringResource(R.string.viewer_mirror_direct_touch), stringResource(R.string.viewer_mirror_trackpad)),
                    if (state.trackpad) 1 else 0,
                    modifier = Modifier.padding(horizontal = D.Space.XS_DP.dp),
                    glyphs = listOf(ViewerGlyph.POINTER, ViewerGlyph.TRACKPAD),
                ) { onTrackpad(it == 1) }
            }
            // Choosing a Space sends input, so it also needs control.
            TextButton(
                onClick = onSpaces,
                enabled = state.controlling && state.canChooseSpace,
                modifier = Modifier.heightIn(min = D.MinTarget.ANDROID.dp),
                shape = MaterialTheme.shapes.small,
                colors = ButtonDefaults.textButtonColors(contentColor = colors.onSurface),
                contentPadding = PaddingValues(horizontal = D.Space.SM_DP.dp),
            ) { Text(stringResource(R.string.viewer_mirror_spaces_title), maxLines = 1) }
            var showInput by remember { mutableStateOf(false) }
            Box {
                ToolbarAction(
                    // The pointer is the Direct segment while controlling.
                    if (state.controlling) ViewerGlyph.MORE else ViewerGlyph.POINTER,
                    stringResource(if (state.controlling) R.string.viewer_mirror_input_title else R.string.viewer_mirror_view_only),
                    onClick = { showInput = true },
                )
                DropdownMenu(expanded = showInput, onDismissRequest = { showInput = false }) {
                    if (state.controlling) {
                        DropdownMenuItem(
                            text = { Text(stringResource(if (state.keyboard) R.string.viewer_mirror_hide_keyboard else R.string.viewer_mirror_show_keyboard)) },
                            onClick = { showInput = false; onKeyboard() },
                        )
                    } else {
                        Text(stringResource(R.string.viewer_mirror_view_only), Modifier.padding(D.Space.MD_DP.dp))
                    }
                    state.controlLabel?.let { label ->
                        DropdownMenuItem(
                            text = { Text(stringResource(label)) },
                            onClick = {
                                showInput = false
                                onControl()
                            },
                        )
                    }
                    DropdownMenuItem(
                        text = { Text(stringResource(R.string.viewer_mirror_controls)) },
                        onClick = { showInput = false; onMore() },
                    )
                }
            }
        }
        ToolbarAction(ViewerGlyph.SETTINGS, stringResource(R.string.viewer_toolbar_settings), onClick = onSettings)
        ToolbarAction(
            ViewerGlyph.DISCONNECT,
            stringResource(R.string.viewer_mode_disconnect),
            state.canDisconnect,
            color = colors.error,
            onClick = onDisconnect,
        )
    }
}

@Composable
private fun ToolbarAction(
    glyph: ViewerGlyph,
    label: String,
    enabled: Boolean = true,
    onClick: () -> Unit,
    color: Color = MaterialTheme.colorScheme.onSurface,
) {
    IconButton(
        onClick = onClick,
        enabled = enabled,
        modifier = Modifier.size(D.MinTarget.ANDROID.dp).semantics { contentDescription = label },
        shape = MaterialTheme.shapes.small,
        colors = IconButtonDefaults.iconButtonColors(contentColor = color),
    ) {
        ToolbarGlyph(glyph)
    }
}

/** Draws [glyph] in the surrounding content color. */
@Composable
private fun ToolbarGlyph(glyph: ViewerGlyph) {
    val ink = LocalContentColor.current.toArgb()
    Canvas(Modifier.size(D.Component.Icon.MD_DP.dp)) {
        val pixels = size.minDimension.toInt()
        val icon = ViewerIcon(glyph, pixels, ink)
        icon.setBounds(0, 0, pixels, pixels)
        drawIntoCanvas { icon.draw(it.nativeCanvas) }
    }
}

@Composable
internal fun ViewerSegments(
    labels: List<String>,
    selected: Int,
    modifier: Modifier = Modifier,
    choiceEnabled: (Int) -> Boolean = { true },
    glyphs: List<ViewerGlyph>? = null,
    onSelect: (Int) -> Unit,
) {
    SingleChoiceSegmentedButtonRow(modifier) {
        labels.forEachIndexed { index, label ->
            val glyph = glyphs?.get(index)
            SegmentedButton(
                selected = selected == index,
                onClick = { onSelect(index) },
                shape = SegmentedButtonDefaults.itemShape(index, labels.size, MaterialTheme.shapes.small),
                enabled = choiceEnabled(index),
                // A glyph segment is a compact square target that speaks its label.
                modifier = if (glyph == null) Modifier.heightIn(min = D.MinTarget.ANDROID.dp)
                else Modifier.size(D.MinTarget.ANDROID.dp)
                    .semantics { contentDescription = label },
                // The segmented content reserves the icon slot and its spacing even when there is
                // no icon, so a glyph drops the 12 dp outer padding: 1 + 18 + 8 + 20 + 1 is the
                // 48 dp target, and the policy's empty-icon offset keeps the glyph centred.
                contentPadding = if (glyph == null) SegmentedButtonDefaults.ContentPadding
                else PaddingValues(horizontal = 1.dp),
                icon = {},
                colors = SegmentedButtonDefaults.colors(
                    activeContainerColor = MaterialTheme.colorScheme.primary,
                    activeContentColor = MaterialTheme.colorScheme.onPrimary,
                    inactiveContainerColor = MaterialTheme.colorScheme.surface,
                    inactiveContentColor = MaterialTheme.colorScheme.onSurface,
                    activeBorderColor = MaterialTheme.colorScheme.primary,
                    inactiveBorderColor = MaterialTheme.colorScheme.outline,
                ),
            ) { if (glyph == null) Text(label) else ToolbarGlyph(glyph) }
        }
    }
}
