package sill.android.kit

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import sill.android.GalaxyType
import sill.protocol.DesignTokens as D

internal val controlShape = RoundedCornerShape(D.Layout.CONTROL_RADIUS_DP.dp)
internal val cardShape = RoundedCornerShape(D.Layout.CARD_RADIUS_DP.dp)
internal val pillShape = RoundedCornerShape(percent = 50)

internal fun GalaxyType.composeStyle(color: Int) = TextStyle(
    color = Color(color),
    fontSize = sp.sp,
    fontWeight = FontWeight(weight),
    lineHeight = lineHeight.sp,
    fontFeatureSettings = if (tabular) "tnum" else null,
)

@Composable
internal fun KitText(
    text: String,
    type: GalaxyType = GalaxyType.BODY,
    color: Int = D.Text.PRIMARY,
    modifier: Modifier = Modifier,
) = BasicText(text, modifier, style = type.composeStyle(color))

internal fun Modifier.kitFace(
    fill: Int?,
    border: Int?,
    shape: RoundedCornerShape = controlShape,
    focused: Boolean = false,
): Modifier {
    val filled = if (fill == null) this else background(Color(fill), shape)
    return when {
        focused -> filled.border(D.Component.Focus.RING_DP.dp, Color(D.Border.FOCUS), shape)
        border != null -> filled.border(D.Layout.HAIRLINE_DP.dp, Color(border), shape)
        else -> filled
    }
}

internal enum class KitSymbol {
    CHECK, CHEVRON_RIGHT, CHEVRON_DOWN, CLOSE, INFO, WARNING, DEVICE, FOLDER, HOME, SETTINGS
}

/** Decorative line icon. The owning control supplies the accessible name. */
@Composable
internal fun KitIcon(
    symbol: KitSymbol,
    modifier: Modifier = Modifier,
    color: Int = D.Fg.SECONDARY,
    sizeDp: Int = D.Component.Icon.MD_DP,
) {
    Canvas(modifier.size(sizeDp.dp)) {
        val unit = size.minDimension / 24f
        val stroke = Stroke(1.75f * unit, cap = StrokeCap.Round, join = StrokeJoin.Round)
        fun line(vararg points: Pair<Int, Int>) {
            val path = Path()
            points.forEachIndexed { index, (x, y) ->
                if (index == 0) path.moveTo(x * unit, y * unit)
                else path.lineTo(x * unit, y * unit)
            }
            drawPath(path, Color(color), style = stroke)
        }
        when (symbol) {
            KitSymbol.CHECK -> line(5 to 12, 10 to 17, 19 to 7)
            KitSymbol.CHEVRON_RIGHT -> line(9 to 6, 15 to 12, 9 to 18)
            KitSymbol.CHEVRON_DOWN -> line(6 to 9, 12 to 15, 18 to 9)
            KitSymbol.CLOSE -> {
                line(6 to 6, 18 to 18)
                line(18 to 6, 6 to 18)
            }
            KitSymbol.INFO -> {
                drawCircle(Color(color), 9 * unit, Offset(12 * unit, 12 * unit), style = stroke)
                line(12 to 11, 12 to 16)
                drawCircle(Color(color), unit, Offset(12 * unit, 8 * unit))
            }
            KitSymbol.WARNING -> {
                line(12 to 3, 22 to 20, 2 to 20, 12 to 3)
                line(12 to 9, 12 to 13)
                drawCircle(Color(color), unit, Offset(12 * unit, 16 * unit))
            }
            KitSymbol.DEVICE -> {
                line(3 to 4, 21 to 4, 21 to 16, 3 to 16, 3 to 4)
                line(12 to 16, 12 to 20)
                line(8 to 20, 16 to 20)
            }
            KitSymbol.FOLDER -> line(3 to 5, 10 to 5, 13 to 8, 21 to 8, 21 to 19, 3 to 19, 3 to 5)
            KitSymbol.HOME -> line(3 to 11, 12 to 3, 21 to 11, 19 to 11, 19 to 21, 5 to 21, 5 to 11, 3 to 11)
            KitSymbol.SETTINGS -> {
                line(4 to 7, 20 to 7)
                line(4 to 17, 20 to 17)
                line(9 to 4, 9 to 10)
                line(15 to 14, 15 to 20)
            }
        }
    }
}
