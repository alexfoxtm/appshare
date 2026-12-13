package sill.android

import android.content.Context
import android.graphics.Color
import android.graphics.Rect
import android.graphics.drawable.ColorDrawable
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import androidx.activity.ComponentDialog
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.ComposeView
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import sill.protocol.DesignTokens as D
import sill.protocol.ViewerModes

internal class MirrorDisplayPopover(
    context: Context,
    displays: List<ViewerModes.Display>,
    currentDisplay: String?,
    canPickDisplay: Boolean,
    onDisplay: (String) -> Unit,
) : ComponentDialog(context, android.R.style.Theme_Material_Dialog_NoActionBar) {
    private val content = ComposeView(context)

    init {
        setContentView(content)
        setCanceledOnTouchOutside(true)
        content.setContent {
            ViewerMaterialTheme(context.viewerPalette()) {
                Surface(shape = MaterialTheme.shapes.medium) {
                    Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(D.Space.SM_DP.dp)) {
                        val choices = mirrorDisplayTargets(displays, currentDisplay)
                        ViewerSegments(
                            labels = listOf(
                                stringResource(R.string.viewer_display_current_screen),
                                stringResource(R.string.viewer_display_virtual),
                            ),
                            selected = choices.indexOfFirst { it != null && it.id == currentDisplay },
                            modifier = Modifier.fillMaxWidth(),
                            choiceEnabled = { index ->
                                canPickDisplay && choices[index] != null
                            },
                        ) { index ->
                            val target = choices[index]
                            if (canPickDisplay && target != null && target.id != currentDisplay) {
                                dismiss()
                                onDisplay(target.id)
                            }
                        }
                        if (displays.size > 1) for (display in displays) {
                            DropdownMenuItem(
                                text = { Text(display.name) },
                                trailingIcon = if (display.id == currentDisplay) {
                                    { Text("✓", color = MaterialTheme.colorScheme.primary) }
                                } else null,
                                enabled = canPickDisplay && display.id != currentDisplay,
                                onClick = { dismiss(); onDisplay(display.id) },
                            )
                        }
                    }
                }
            }
        }
    }

    fun showAt(anchor: View, workspace: Rect?) {
        val frame = Rect().also(anchor::getWindowVisibleDisplayFrame)
        val pane = workspace?.let { Rect(it).apply { if (!intersect(frame)) setEmpty() } } ?: frame
        val position = IntArray(2).also(anchor::getLocationOnScreen)
        val gap = GalaxyChrome.dp(context, D.Space.SM_DP)
        val width = minOf(pane.width(), GalaxyChrome.dp(context, D.Component.EmptyState.MAX_WIDTH_DP))
        if (width <= 0 || pane.height() <= 0) {
            dismiss()
            return
        }
        window?.addFlags(WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN)
        show()
        content.measure(
            View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(pane.height(), View.MeasureSpec.AT_MOST),
        )
        val height = content.measuredHeight.coerceIn(1, pane.height())
        val below = position[1] + anchor.height + gap
        val top = if (below + height <= pane.bottom) below else position[1] - gap - height
        window?.apply {
            setBackgroundDrawable(ColorDrawable(Color.TRANSPARENT))
            setDimAmount(0f)
            setLayout(width, height)
            setGravity(Gravity.TOP or Gravity.LEFT)
            attributes = attributes.apply {
                x = (position[0] + anchor.width / 2 - width / 2).coerceIn(pane.left, pane.right - width)
                y = top.coerceIn(pane.top, pane.bottom - height)
            }
        }
    }
}
