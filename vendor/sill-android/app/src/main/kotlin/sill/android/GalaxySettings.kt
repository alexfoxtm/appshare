package sill.android

import android.content.Context
import android.graphics.drawable.ColorDrawable
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import androidx.activity.ComponentDialog
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Card
import androidx.compose.material3.darkColorScheme
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.adaptive.currentWindowAdaptiveInfo
import androidx.compose.runtime.Composable
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.ComposeView
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.paneTitle
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.core.view.WindowCompat
import sill.protocol.WindowBand
import sill.protocol.DesignTokens as D

internal class GalaxySettingsDialog(
    context: Context,
    subtitle: String? = null,
    picture: @Composable ColumnScope.() -> Unit,
    appearance: @Composable ColumnScope.() -> Unit,
    input: @Composable ColumnScope.() -> Unit,
    network: @Composable ColumnScope.() -> Unit,
) : ComponentDialog(context, R.style.Theme_AppShare) {
    init {
        val version = "Version ${BuildInfo.version(context)} (${BuildInfo.BUILD})"
        setContentView(ComposeView(context).apply {
            setContent {
                val palette = context.viewerPalette()
                SideEffect {
                    window?.let {
                        val light = palette == D.Palette.light
                        WindowCompat.getInsetsController(it, it.decorView).apply {
                            isAppearanceLightStatusBars = light
                            isAppearanceLightNavigationBars = light
                        }
                    }
                }
                val posture = currentWindowAdaptiveInfo().windowPosture
                val hinge = posture.hingeList.firstOrNull { it.isSeparating || it.isOccluding }
                val density = LocalDensity.current
                val paneInset = when {
                    hinge == null -> Modifier
                    hinge.isVertical -> Modifier.width(with(density) { hinge.bounds.left.toDp() })
                    posture.isTabletop -> Modifier.padding(top = with(density) { hinge.bounds.bottom.toDp() })
                    else -> Modifier.height(with(density) { hinge.bounds.top.toDp() })
                }
                // A tabletop pane sits below the hinge, so the hinge offset already
                // covers the status bar: do not pad the top safe inset a second time.
                val belowHinge = hinge != null && !hinge.isVertical && posture.isTabletop
                Box(Modifier.fillMaxSize().background(Color(palette.bgCanvas))) {
                    Box(paneInset) {
                        SettingsScreen(
                            palette, subtitle, version, ::dismiss, belowHinge,
                            picture, appearance, input, network,
                        )
                    }
                }
            }
        })
        window?.let {
            it.setBackgroundDrawable(ColorDrawable(context.viewerPalette().bgCanvas))
            WindowCompat.setDecorFitsSystemWindows(it, false)
        }
    }

    override fun show() {
        super.show()
        window?.setLayout(MATCH_PARENT, MATCH_PARENT)
    }
}

@Composable
private fun SettingsScreen(
    palette: D.Palette,
    subtitle: String?,
    version: String,
    onDismiss: () -> Unit,
    belowHinge: Boolean,
    picture: @Composable ColumnScope.() -> Unit,
    appearance: @Composable ColumnScope.() -> Unit,
    input: @Composable ColumnScope.() -> Unit,
    network: @Composable ColumnScope.() -> Unit,
) {
    MaterialTheme(colorScheme = darkColorScheme(
        primary = Color(palette.textBrand),
        background = Color(palette.bgCanvas),
        onBackground = Color(palette.textPrimary),
        surface = Color(palette.bgSurface),
        onSurface = Color(palette.textPrimary),
        surfaceContainer = Color(palette.bgSurface),
        onSurfaceVariant = Color(palette.textSecondary),
        outlineVariant = Color(palette.borderPrimary),
    )) {
        val safeDrawing = if (belowHinge) {
            WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal + WindowInsetsSides.Bottom)
        } else {
            WindowInsets.safeDrawing
        }
        Column(
            Modifier.fillMaxSize().background(Color(palette.bgCanvas))
                .windowInsetsPadding(safeDrawing)
                .semantics { paneTitle = "Settings" },
        ) {
            Row(
                Modifier.fillMaxWidth().padding(horizontal = D.Layout.GUTTER_DP.dp, vertical = D.Space.SM_DP.dp),
                horizontalArrangement = Arrangement.spacedBy(D.Space.SM_DP.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column(Modifier.weight(1f)) {
                    Text(
                        "Settings",
                        style = MaterialTheme.typography.titleLarge,
                        color = MaterialTheme.colorScheme.onBackground,
                        modifier = Modifier.semantics { heading() },
                    )
                    subtitle?.let {
                        Text(
                            it,
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
                TextButton(onClick = onDismiss) { Text("Done") }
            }
            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
            BoxWithConstraints(Modifier.fillMaxSize()) {
                val wide = maxWidth >= WindowBand.MEDIUM_DP.dp
                Column(
                    Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(D.Layout.GUTTER_DP.dp),
                    verticalArrangement = Arrangement.spacedBy(D.Space.LG_DP.dp),
                ) {
                    SettingsPair(wide, "Picture", picture, "Appearance", appearance)
                    SettingsPair(wide, "Input", input, "Network", network)
                    SettingsGroup("About", Modifier.fillMaxWidth()) {
                        SettingsRow("AppShare", detail = version)
                    }
                }
            }
        }
    }

}

@Composable
private fun SettingsPair(
    wide: Boolean,
    firstTitle: String,
    first: @Composable ColumnScope.() -> Unit,
    secondTitle: String,
    second: @Composable ColumnScope.() -> Unit,
) {
    if (wide) {
        Row(horizontalArrangement = Arrangement.spacedBy(D.Space.LG_DP.dp)) {
            SettingsGroup(firstTitle, Modifier.weight(1f), first)
            SettingsGroup(secondTitle, Modifier.weight(1f), second)
        }
    } else {
        SettingsGroup(firstTitle, Modifier.fillMaxWidth(), first)
        SettingsGroup(secondTitle, Modifier.fillMaxWidth(), second)
    }
}

@Composable
internal fun SettingsRow(
    title: String,
    detail: String? = null,
    trailing: String? = null,
    onClick: (() -> Unit)? = null,
) {
    val headline: @Composable () -> Unit = { Text(title, style = MaterialTheme.typography.bodyLarge) }
    val supporting: (@Composable () -> Unit)? = detail?.let {
        { Text(it, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant) }
    }
    val accessory: (@Composable () -> Unit)? = trailing?.let {
        { Text(it, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant) }
    }
    if (onClick == null) {
        ListItem(
            headlineContent = headline,
            supportingContent = supporting,
            trailingContent = accessory,
        )
    } else {
        ListItem(
            onClick = onClick,
            content = headline,
            supportingContent = supporting,
            trailingContent = accessory,
        )
    }
}

@Composable
private fun SettingsGroup(title: String, modifier: Modifier, content: @Composable ColumnScope.() -> Unit) {
    Column(modifier, verticalArrangement = Arrangement.spacedBy(D.Space.XS_DP.dp)) {
        Text(
            title,
            style = MaterialTheme.typography.titleMedium,
            color = MaterialTheme.colorScheme.onBackground,
            modifier = Modifier.semantics { heading() },
        )
        Card(
            modifier = Modifier.fillMaxWidth(),
            shape = RoundedCornerShape(D.Layout.CARD_RADIUS_DP.dp),
            colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface),
        ) {
            content()
        }
    }
}

@Composable
internal fun SettingsPictureQuality(current: Int?, scopedWindow: Boolean, onSelect: (Int) -> Unit) {
    val editable = current != null && !scopedWindow
    var open by remember(editable) { mutableStateOf(false) }
    val openMenu: (() -> Unit)? = if (editable) ({ open = true }) else null
    Box(Modifier.fillMaxWidth()) {
        SettingsRow(
            "Picture quality",
            trailing = current?.let(PictureQuality::title) ?: "Mac has not reported a quality",
            onClick = openMenu,
        )
        if (editable) {
            DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
                for (rate in PictureQuality.choices) {
                    DropdownMenuItem(
                        text = { Text(PictureQuality.title(rate)) },
                        trailingIcon = if (rate == current) {
                            { Text("✓") }
                        } else {
                            null
                        },
                        onClick = {
                            open = false
                            if (rate != current) onSelect(rate)
                        },
                    )
                }
            }
        }
    }
    if (scopedWindow) {
        SettingsRow("Set on the Mac", detail = "Picture quality is read-only for a shared window.")
    }
}

@Composable
internal fun SettingsNetwork(model: ChooserModel, onExit: () -> Unit) {
    SettingsRow("AppShare Network", detail = model.networkStatus)
    if (model.networkAccount.isNotBlank()) SettingsRow("Account", detail = model.networkAccount)
    for (slot in model.slots) {
        val action = when (slot.id) {
            "signIn" -> model.onConnectNetwork ?: model.onSignIn
            "signOut", "signOutToo" -> model.onSignOut
            "networkCancel" -> model.onCancelAuth
            else -> continue
        }
        val label = if (slot.id == "signIn") model.networkConnectLabel ?: slot.label else slot.label
        SettingsRow(label, onClick = { onExit(); action() })
    }
}

@Composable
internal fun SettingsToggle(label: String, checked: Boolean, onChange: (Boolean) -> Unit) {
    ListItem(
        headlineContent = { Text(label) },
        trailingContent = {
            Switch(checked, onCheckedChange = null)
        },
        modifier = Modifier.toggleable(checked, role = Role.Switch, onValueChange = onChange),
    )
}

@Composable
internal fun SettingsTheme(appearance: ViewerAppearance) {
    var open by remember { mutableStateOf(false) }
    Box {
        SettingsRow("Theme", trailing = appearance.label(appearance.selection), onClick = { open = true })
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            for (option in D.Appearance.entries) {
                val selected = option == appearance.selection
                DropdownMenuItem(
                    text = { Text(appearance.label(option)) },
                    modifier = Modifier.semantics { this.selected = selected },
                    trailingIcon = if (selected) {
                        {
                            Text(
                                "✓",
                                color = MaterialTheme.colorScheme.primary,
                                modifier = Modifier.clearAndSetSemantics {},
                            )
                        }
                    } else {
                        null
                    },
                    onClick = {
                        open = false
                        appearance.choose(option)
                    },
                )
            }
        }
    }
}
