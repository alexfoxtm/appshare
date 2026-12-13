package sill.android.kit

import android.view.WindowManager
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.paneTitle
import androidx.compose.ui.semantics.semantics
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntRect
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.window.DialogWindowProvider
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupProperties
import androidx.compose.ui.window.PopupPositionProvider
import sill.android.GalaxyType
import sill.protocol.DesignTokens as D

@Composable
internal fun KitSelect(
    label: String, options: List<String>, selected: Int?, onSelect: (Int) -> Unit,
    modifier: Modifier = Modifier, placeholder: String = label, hint: String? = null, error: String? = null,
    enabled: Boolean = true,
) {
    var expanded by remember { mutableStateOf(false) }
    val interactions = remember { MutableInteractionSource() }
    val focused by interactions.collectIsFocusedAsState()
    Field(label, hint, error, modifier) {
        Box {
            Row(
                Modifier.fillMaxWidth().heightIn(min = D.MinTarget.ANDROID.dp)
                    .fieldSemantics(label, error)
                    .clickable(interactions, null, enabled, role = Role.Button) { expanded = true }
                    .kitFace(
                        if (expanded && enabled) D.Bg.CONTROL_OPEN else D.Bg.CONTROL,
                        if (error == null) D.Border.PRIMARY else D.Border.ERROR,
                        focused = focused,
                    )
                    .padding(horizontal = D.Space.LG_DP.dp, vertical = D.Space.SM_DP.dp),
                horizontalArrangement = Arrangement.spacedBy(D.Space.SM_DP.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                val value = selected?.let(options::getOrNull)
                val color = when {
                    !enabled -> D.Text.DISABLED
                    value == null -> D.Text.TERTIARY
                    else -> D.Text.PRIMARY
                }
                KitText(value ?: placeholder, color = color, modifier = Modifier.weight(1f))
                KitIcon(KitSymbol.CHEVRON_DOWN, color = if (enabled) D.Fg.SECONDARY else D.Fg.DISABLED)
            }
            if (expanded && enabled) {
                KitMenu(options, onDismiss = { expanded = false }, selected = selected) {
                    expanded = false
                    onSelect(it)
                }
            }
        }
    }
}

/** Place in a Box with its trigger so the popup has a stable anchor. */
@Composable
internal fun KitMenu(
    items: List<String>, onDismiss: () -> Unit, selected: Int? = null, onSelect: (Int) -> Unit,
) {
    Popup(MenuPosition, onDismissRequest = onDismiss, properties = PopupProperties(focusable = true)) {
        Column(
            Modifier.widthIn(max = D.Component.EmptyState.MAX_WIDTH_DP.dp).width(IntrinsicSize.Max)
                .heightIn(max = D.Component.EmptyState.MAX_WIDTH_DP.dp)
                .kitFace(D.Bg.SURFACE, D.Border.PRIMARY, cardShape)
                .verticalScroll(rememberScrollState()).padding(D.Space.SM_DP.dp),
        ) {
            items.forEachIndexed { index, item ->
                if (index > 0) KitDivider()
                val interactions = remember { MutableInteractionSource() }
                val focused by interactions.collectIsFocusedAsState()
                val choose = { onSelect(index) }
                val action = if (selected == null) {
                    Modifier.clickable(interactions, null, role = Role.Button, onClick = choose)
                } else {
                    Modifier.selectable(selected == index, interactions, null, role = Role.RadioButton, onClick = choose)
                }
                Row(
                    Modifier.fillMaxWidth().sizeIn(minWidth = D.MinTarget.ANDROID.dp, minHeight = D.MinTarget.ANDROID.dp).then(action)
                        .kitFace(if (selected == index) D.Bg.BRAND_SUBTLE else null, null, focused = focused)
                        .padding(horizontal = D.Space.SM_DP.dp),
                    horizontalArrangement = Arrangement.spacedBy(D.Space.SM_DP.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    KitText(item, GalaxyType.CALLOUT, modifier = Modifier.weight(1f))
                    if (selected == index) KitIcon(KitSymbol.CHECK, color = D.Fg.BRAND)
                }
            }
        }
    }
}

private object MenuPosition : PopupPositionProvider {
    override fun calculatePosition(
        anchorBounds: IntRect, windowSize: IntSize, layoutDirection: LayoutDirection, popupContentSize: IntSize,
    ): IntOffset {
        val start = if (layoutDirection == LayoutDirection.Ltr) anchorBounds.left else anchorBounds.right - popupContentSize.width
        val maxX = (windowSize.width - popupContentSize.width).coerceAtLeast(0)
        val maxY = (windowSize.height - popupContentSize.height).coerceAtLeast(0)
        val y = if (anchorBounds.bottom <= maxY) anchorBounds.bottom else anchorBounds.top - popupContentSize.height
        return IntOffset(start.coerceIn(0, maxX), y.coerceIn(0, maxY))
    }
}

@Composable
internal fun KitModal(title: String, onDismiss: () -> Unit, content: @Composable ColumnScope.() -> Unit) =
    Overlay(title, onDismiss, Alignment.Center, cardShape, content)

@Composable
internal fun KitSheet(title: String, onDismiss: () -> Unit, content: @Composable ColumnScope.() -> Unit) =
    Overlay(title, onDismiss, Alignment.BottomCenter, RoundedCornerShape(D.Radius.LG_DP.dp), content)

@Composable
private fun Overlay(
    title: String, onDismiss: () -> Unit, alignment: Alignment, shape: RoundedCornerShape,
    content: @Composable ColumnScope.() -> Unit,
) {
    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false),
    ) {
        val window = (LocalView.current.parent as? DialogWindowProvider)?.window
        SideEffect { window?.clearFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND) }
        Box(Modifier.fillMaxSize(), contentAlignment = alignment) {
            Box(
                Modifier.matchParentSize().background(Color(D.Bg.SCRIM))
                    .clickable(null, null, onClickLabel = "Dismiss", onClick = onDismiss),
            )
            Column(
                Modifier.windowInsetsPadding(WindowInsets.safeDrawing.union(WindowInsets.ime))
                    .padding(D.Space.LG_DP.dp).widthIn(max = D.Component.EmptyState.MAX_WIDTH_DP.dp).fillMaxWidth()
                    .semantics { paneTitle = title }
                    .kitFace(D.Bg.SURFACE, D.Border.PRIMARY, shape)
                    .pointerInput(Unit) { detectTapGestures(onTap = {}) }
                    .verticalScroll(rememberScrollState()).padding(D.Space.LG_DP.dp),
                verticalArrangement = Arrangement.spacedBy(D.Space.SM_DP.dp),
            ) {
                KitText(title, GalaxyType.TITLE)
                content()
            }
        }
    }
}
