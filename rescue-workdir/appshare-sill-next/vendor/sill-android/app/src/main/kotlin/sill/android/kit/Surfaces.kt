package sill.android.kit

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import sill.android.AppShareStatus
import sill.android.AppShareTone
import sill.android.GalaxyType
import sill.protocol.DesignTokens as D

@Composable
internal fun KitCard(modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) {
    Column(
        modifier.kitFace(D.Bg.SURFACE, D.Border.PRIMARY, cardShape).padding(D.Layout.GUTTER_DP.dp),
        verticalArrangement = Arrangement.spacedBy(D.Space.SM_DP.dp),
        content = content,
    )
}

@Composable
internal fun KitDivider(modifier: Modifier = Modifier) {
    Spacer(modifier.fillMaxWidth().height(D.Layout.HAIRLINE_DP.dp).background(Color(D.Border.PRIMARY)))
}

@Composable
internal fun KitListRow(
    title: String, modifier: Modifier = Modifier, detail: String? = null,
    icon: KitSymbol? = null, trailing: KitSymbol? = null,
    selected: Boolean = false, onClick: (() -> Unit)? = null,
) {
    val interactions = remember { MutableInteractionSource() }
    val focused by interactions.collectIsFocusedAsState()
    val action = if (onClick == null) Modifier else Modifier.clickable(interactions, null, onClick = onClick)
    Row(
        modifier.fillMaxWidth().heightIn(min = D.Layout.ROW_MIN_HEIGHT_DP.dp)
            .then(action)
            .kitFace(if (selected) D.Bg.BRAND_SUBTLE else null, null, focused = focused)
            .padding(horizontal = D.Layout.GUTTER_DP.dp, vertical = D.Space.SM_DP.dp),
        horizontalArrangement = Arrangement.spacedBy(D.Layout.ICON_GAP_DP.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(Modifier.width(D.Layout.ICON_SLOT_DP.dp), contentAlignment = Alignment.Center) {
            if (icon != null) KitIcon(icon)
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(D.Layout.LINE_GAP_DP.dp)) {
            KitText(title, GalaxyType.HEADLINE)
            if (detail != null) KitText(detail, GalaxyType.CALLOUT, D.Text.SECONDARY)
        }
        Box(Modifier.width(D.Layout.ACCESSORY_SLOT_DP.dp), contentAlignment = Alignment.Center) {
            if (trailing != null) KitIcon(trailing)
        }
    }
}

@Composable
internal fun KitBadge(label: String, modifier: Modifier = Modifier, tone: AppShareTone = AppShareTone.GRAY) {
    val swatch = tone.badge
    Row(
        modifier.heightIn(min = D.Component.Badge.SM_DP.dp)
            .kitFace(swatch.fill, swatch.border, pillShape)
            .padding(horizontal = D.Component.Badge.PAD_X_DP.dp),
        horizontalArrangement = Arrangement.spacedBy(D.Space.XS_DP.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Spacer(Modifier.size(D.Component.Badge.DOT_DP.dp).background(Color(swatch.mark), pillShape))
        KitText(label, GalaxyType.CAPTION, swatch.label)
    }
}

@Composable
internal fun KitAvatar(initials: String, modifier: Modifier = Modifier) {
    Box(
        modifier.sizeIn(minWidth = D.Component.FeaturedIcon.SM_DP.dp, minHeight = D.Component.FeaturedIcon.SM_DP.dp)
            .kitFace(D.Bg.CONTROL, D.Border.PRIMARY, pillShape)
            .padding(D.Space.SM_DP.dp),
        contentAlignment = Alignment.Center,
    ) { KitText(initials, GalaxyType.CALLOUT, D.Text.SECONDARY) }
}

internal data class KitDestination(val label: String, val icon: KitSymbol)

@Composable
internal fun KitTabs(tabs: List<String>, selected: Int, onSelect: (Int) -> Unit, modifier: Modifier = Modifier) {
    Row(
        modifier.selectableGroup().kitFace(D.Bg.CONTROL, D.Border.PRIMARY)
            .padding(D.Component.Segment.INSET_DP.dp),
    ) {
        tabs.forEachIndexed { index, label ->
            SelectionItem(label, selected == index, { onSelect(index) }, Modifier.weight(1f))
        }
    }
}

@Composable
internal fun KitNavBar(
    destinations: List<KitDestination>, selected: Int, onSelect: (Int) -> Unit, modifier: Modifier = Modifier,
) {
    Column(modifier.background(Color(D.Bg.SURFACE))) {
        KitDivider()
        Row(Modifier.fillMaxWidth().selectableGroup().padding(D.Space.SM_DP.dp)) {
            destinations.forEachIndexed { index, destination ->
                SelectionItem(destination.label, selected == index, { onSelect(index) }, Modifier.weight(1f), destination.icon)
            }
        }
    }
}

@Composable
private fun SelectionItem(
    label: String, selected: Boolean, onClick: () -> Unit, modifier: Modifier, icon: KitSymbol? = null,
) {
    val interactions = remember { MutableInteractionSource() }
    val focused by interactions.collectIsFocusedAsState()
    Column(
        modifier.heightIn(min = D.MinTarget.ANDROID.dp)
            .selectable(selected, interactions, null, role = Role.Tab, onClick = onClick)
            .kitFace(if (selected) D.Bg.CONTROL_OPEN else null, null, focused = focused)
            .padding(D.Space.SM_DP.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(D.Space.XS_DP.dp, Alignment.CenterVertically),
    ) {
        if (icon != null) KitIcon(icon, color = if (selected) D.Fg.BRAND else D.Fg.SECONDARY)
        KitText(label, if (icon == null) GalaxyType.CALLOUT else GalaxyType.BAR_LABEL, if (selected) D.Text.PRIMARY else D.Text.SECONDARY)
    }
}

@Composable
internal fun KitProgressBar(progress: Float, modifier: Modifier = Modifier) {
    val fraction = if (progress.isNaN()) 0f else progress.coerceIn(0f, 1f)
    Box(
        modifier.fillMaxWidth().height(D.Component.Progress.HEIGHT_DP.dp).clip(pillShape)
            .background(Color(D.Bg.CONTROL))
            .semantics { progressBarRangeInfo = ProgressBarRangeInfo(fraction, 0f..1f) },
    ) {
        Spacer(Modifier.fillMaxHeight().fillMaxWidth(fraction).background(Color(D.Fg.BRAND), pillShape))
    }
}

@Composable
internal fun KitEmptyState(
    title: String, detail: String, icon: KitSymbol, modifier: Modifier = Modifier,
    actions: @Composable () -> Unit = {},
) {
    val swatch = AppShareTone.GRAY.featured
    Column(
        modifier.widthIn(max = D.Component.EmptyState.MAX_WIDTH_DP.dp).padding(D.Space.LG_DP.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(D.Space.SM_DP.dp),
    ) {
        Box(Modifier.size(D.Component.FeaturedIcon.MD_DP.dp).kitFace(swatch.fill, swatch.border, pillShape), contentAlignment = Alignment.Center) {
            KitIcon(icon, color = swatch.mark, sizeDp = D.Component.FeaturedIcon.GLYPH_MD_DP)
        }
        KitText(title, GalaxyType.TITLE)
        KitText(detail, GalaxyType.CALLOUT, D.Text.SECONDARY)
        actions()
    }
}

@Composable
internal fun KitToast(message: String, modifier: Modifier = Modifier) {
    Box(
        modifier.kitFace(D.Bg.SURFACE, D.Border.PRIMARY, cardShape)
            .semantics { liveRegion = LiveRegionMode.Polite }
            .padding(horizontal = D.Space.LG_DP.dp, vertical = D.Space.SM_DP.dp),
    ) { KitText(message, GalaxyType.CALLOUT) }
}

@Composable
internal fun KitAlertBanner(
    status: AppShareStatus, title: String, detail: String? = null, modifier: Modifier = Modifier,
    actions: @Composable () -> Unit = {},
) {
    val swatch = status.tone.badge
    val icon = when (status) {
        AppShareStatus.SUCCESS -> KitSymbol.CHECK
        AppShareStatus.WARNING -> KitSymbol.WARNING
        AppShareStatus.ERROR -> KitSymbol.INFO
    }
    Row(
        modifier.kitFace(swatch.fill, swatch.border, cardShape)
            .semantics { liveRegion = LiveRegionMode.Polite }.padding(D.Space.LG_DP.dp),
        horizontalArrangement = Arrangement.spacedBy(D.Space.SM_DP.dp),
    ) {
        KitIcon(icon, color = swatch.mark)
        Column(verticalArrangement = Arrangement.spacedBy(D.Layout.LINE_GAP_DP.dp)) {
            KitText(title, GalaxyType.HEADLINE, swatch.label)
            if (detail != null) KitText(detail, GalaxyType.CALLOUT, swatch.label)
            actions()
        }
    }
}
