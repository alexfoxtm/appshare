package sill.android.kit

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.LocalTextSelectionColors
import androidx.compose.foundation.text.selection.TextSelectionColors
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.error
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.unit.dp
import sill.android.ButtonHierarchy
import sill.android.ButtonLook
import sill.android.ButtonSize
import sill.android.CodeEntry
import sill.android.CodePhase
import sill.android.GalaxyType
import sill.protocol.DesignTokens as D

@Composable
internal fun KitButton(
    label: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    hierarchy: ButtonHierarchy = ButtonHierarchy.PRIMARY,
    size: ButtonSize = ButtonSize.MD,
    enabled: Boolean = true,
    icon: KitSymbol? = null,
) {
    val interactions = remember { MutableInteractionSource() }
    val pressed by interactions.collectIsPressedAsState()
    val focused by interactions.collectIsFocusedAsState()
    val look = ButtonLook.of(hierarchy, pressed, enabled)
    Box(
        modifier.sizeIn(minWidth = D.MinTarget.ANDROID.dp, minHeight = D.MinTarget.ANDROID.dp)
            .clickable(interactions, null, enabled, role = Role.Button, onClick = onClick),
        contentAlignment = Alignment.Center,
        propagateMinConstraints = true,
    ) {
        Row(
            Modifier.heightIn(min = size.visualDp.dp)
                .padding(vertical = ((D.MinTarget.ANDROID - size.visualDp).coerceAtLeast(0) / 2).dp)
                .kitFace(look.fill, look.border, focused = focused)
                .padding(horizontal = if (size == ButtonSize.SM) D.Component.Button.PAD_SM_DP.dp else D.Component.Button.PAD_DP.dp),
            horizontalArrangement = Arrangement.spacedBy(D.Component.Button.ICON_GAP_DP.dp, Alignment.CenterHorizontally),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (icon != null) KitIcon(icon, color = look.label)
            KitText(label, if (size == ButtonSize.SM) GalaxyType.CALLOUT else GalaxyType.BODY, look.label)
        }
    }
}

@Composable
internal fun Field(
    label: String, hint: String?, problem: String?, modifier: Modifier,
    content: @Composable () -> Unit,
) {
    Column(modifier, verticalArrangement = Arrangement.spacedBy(D.Layout.LINE_GAP_DP.dp)) {
        KitText(label, GalaxyType.CALLOUT, D.Text.SECONDARY, Modifier.clearAndSetSemantics {})
        content()
        if (problem != null) KitText(problem, GalaxyType.FOOTNOTE, D.Text.ERROR)
        else if (hint != null) KitText(hint, GalaxyType.FOOTNOTE, D.Text.SECONDARY)
    }
}

internal fun Modifier.fieldSemantics(label: String, problem: String?) = semantics {
    contentDescription = label
    if (problem != null) error(problem)
}

@Composable
internal fun KitTextField(
    label: String, value: String, onValueChange: (String) -> Unit,
    modifier: Modifier = Modifier, placeholder: String? = null, hint: String? = null,
    error: String? = null, enabled: Boolean = true,
    keyboardOptions: KeyboardOptions = KeyboardOptions.Default,
) {
    val interactions = remember { MutableInteractionSource() }
    val focused by interactions.collectIsFocusedAsState()
    val selection = TextSelectionColors(Color(D.Border.FOCUS), Color(D.Bg.BRAND_SUBTLE))
    Field(label, hint, error, modifier) {
        CompositionLocalProvider(LocalTextSelectionColors provides selection) {
            BasicTextField(
                value, onValueChange, Modifier.fillMaxWidth().fieldSemantics(label, error),
                enabled = enabled,
                textStyle = GalaxyType.BODY.composeStyle(if (enabled) D.Text.PRIMARY else D.Text.DISABLED),
                singleLine = true,
                keyboardOptions = keyboardOptions,
                interactionSource = interactions,
                cursorBrush = SolidColor(Color(D.Border.FOCUS)),
                decorationBox = { editor ->
                    Box(
                        Modifier.fillMaxWidth().heightIn(min = D.MinTarget.ANDROID.dp)
                            .kitFace(D.Bg.CONTROL, if (error == null) D.Border.PRIMARY else D.Border.ERROR, focused = focused)
                            .padding(horizontal = D.Space.LG_DP.dp, vertical = D.Space.SM_DP.dp),
                        contentAlignment = Alignment.CenterStart,
                    ) {
                        if (value.isEmpty() && placeholder != null) KitText(placeholder, color = D.Text.TERTIARY)
                        editor()
                    }
                },
            )
        }
    }
}

@Composable
internal fun KitCodeInput(
    label: String, value: String, onValueChange: (String) -> Unit,
    modifier: Modifier = Modifier, hint: String? = null, phase: CodePhase = CodePhase.Entry,
) {
    val entry = CodeEntry.of(value)
    val problem = (phase as? CodePhase.Error)?.message
    val enabled = phase != CodePhase.Verifying
    val focusIndex = entry.activeIndex ?: CodeEntry.COUNT - 1
    val interactions = remember { MutableInteractionSource() }
    val focused by interactions.collectIsFocusedAsState()
    Field(label, hint, problem, modifier) {
        BasicTextField(
            TextFieldValue(entry.code, TextRange(entry.code.length)),
            { edited -> onValueChange(CodeEntry.of(edited.text).code) },
            Modifier.widthIn(max = (
                D.Component.CodeCell.WIDTH_DP * CodeEntry.COUNT + D.Space.SM_DP * (CodeEntry.COUNT - 2) + D.Space.LG_DP
            ).dp).fillMaxWidth().fieldSemantics(label, problem),
            enabled = enabled,
            singleLine = true,
            textStyle = GalaxyType.DISPLAY.composeStyle(D.Text.PRIMARY).copy(color = Color.Transparent),
            cursorBrush = SolidColor(Color.Transparent),
            interactionSource = interactions,
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.NumberPassword),
            decorationBox = { editor ->
                Box {
                    // Keep one real editor for the keyboard, paste and accessibility.
                    Box(Modifier.matchParentSize(), propagateMinConstraints = true) {
                        CompositionLocalProvider(
                            LocalTextSelectionColors provides TextSelectionColors(Color(D.Border.FOCUS), Color.Transparent),
                        ) { editor() }
                    }
                    Row(Modifier.fillMaxWidth().clearAndSetSemantics {}, horizontalArrangement = Arrangement.spacedBy(D.Space.LG_DP.dp)) {
                        CodeEntry.groups.forEach { group ->
                            Row(Modifier.weight(1f), horizontalArrangement = Arrangement.spacedBy(D.Space.SM_DP.dp)) {
                                group.forEach { index ->
                                    Box(
                                        Modifier.weight(1f).heightIn(min = D.Component.CodeCell.HEIGHT_DP.dp)
                                            .kitFace(
                                                D.Bg.CONTROL,
                                                if (problem == null) D.Border.PRIMARY else D.Border.ERROR,
                                                focused = focused && index == focusIndex && problem == null,
                                            ),
                                        contentAlignment = Alignment.Center,
                                    ) {
                                        KitText(entry.digit(index)?.toString().orEmpty(), GalaxyType.DISPLAY)
                                    }
                                }
                            }
                        }
                    }
                }
            },
        )
    }
}

@Composable
internal fun KitToggle(
    label: String, checked: Boolean, onCheckedChange: (Boolean) -> Unit,
    modifier: Modifier = Modifier, enabled: Boolean = true,
) = CheckControl(label, checked, onCheckedChange, modifier, enabled, Role.Switch) {
    Box(
        Modifier.size(D.Space.XXXL_DP.dp, D.Space.XL_DP.dp)
            .kitFace(if (checked && enabled) D.Fg.BRAND else D.Bg.CONTROL, D.Border.PRIMARY, pillShape)
            .padding(D.Space.XS_DP.dp),
        contentAlignment = if (checked) Alignment.CenterEnd else Alignment.CenterStart,
    ) {
        Box(Modifier.size(D.Space.LG_DP.dp).background(Color(if (enabled) D.Fg.PRIMARY else D.Fg.DISABLED), pillShape))
    }
}

@Composable
internal fun KitCheckbox(
    label: String, checked: Boolean, onCheckedChange: (Boolean) -> Unit,
    modifier: Modifier = Modifier, enabled: Boolean = true,
) = CheckControl(label, checked, onCheckedChange, modifier, enabled, Role.Checkbox) {
    Box(
        Modifier.size(D.Component.Icon.LG_DP.dp)
            .kitFace(if (checked && enabled) D.Fg.BRAND else D.Bg.CONTROL, D.Border.PRIMARY),
        contentAlignment = Alignment.Center,
    ) {
        if (checked) KitIcon(KitSymbol.CHECK, color = if (enabled) D.Text.ON_ACTION else D.Fg.DISABLED)
    }
}

@Composable
private fun CheckControl(
    label: String, checked: Boolean, onCheckedChange: (Boolean) -> Unit, modifier: Modifier,
    enabled: Boolean, role: Role, indicator: @Composable () -> Unit,
) {
    val interactions = remember { MutableInteractionSource() }
    val focused by interactions.collectIsFocusedAsState()
    Row(
        modifier.heightIn(min = D.MinTarget.ANDROID.dp)
            .toggleable(checked, interactions, null, enabled, role, onCheckedChange)
            .kitFace(null, null, focused = focused)
            .padding(horizontal = D.Space.SM_DP.dp),
        horizontalArrangement = Arrangement.spacedBy(D.Space.SM_DP.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        indicator()
        KitText(label, color = if (enabled) D.Text.PRIMARY else D.Text.DISABLED)
    }
}
