package sill.android

import android.app.Activity
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.GradientDrawable
import android.view.Gravity
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import androidx.core.view.descendants
import android.os.Looper
import java.util.concurrent.Executor
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowDialog
import sill.protocol.DesignTokens

/** iPhone approval sheet: semibold title, centred mono code, filled Approve, bordered password. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], manifest = Config.NONE, qualifiers = "w375dp-h720dp-mdpi")
class ApprovalSheetTest {
    @Test fun twoButtonsAndACentredCode() {
        val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        var declined = 0
        ApprovalSheet(activity).show(
            comparison = "48",
            challenge = ByteArray(32),
            macID = "fixture-mac",
            executor = Executor { it.run() },
            onApprove = {},
            onDecline = { declined += 1 },
        )
        shadowOf(Looper.getMainLooper()).idle()
        val dialog = ShadowDialog.getLatestDialog()
        val sheet = (dialog.window!!.decorView as android.view.ViewGroup).descendants
            .filterIsInstance<LinearLayout>()
            .single { it.childCount == 5 }
        val title = sheet.getChildAt(0) as TextView
        val code = sheet.getChildAt(1) as TextView
        val body = sheet.getChildAt(2) as TextView
        val approve = sheet.getChildAt(3) as Button
        val password = sheet.getChildAt(4) as Button
        val pad = (DesignTokens.Space.XL_DP * activity.resources.displayMetrics.density).toInt()
        val gap = (DesignTokens.Space.LG_DP * activity.resources.displayMetrics.density).toInt()

        assertEquals(pad, sheet.paddingLeft)
        assertEquals(pad, sheet.paddingTop)
        assertEquals(pad, sheet.paddingRight)
        assertEquals(pad, sheet.paddingBottom)
        assertEquals(DesignTokens.Neutral.CANVAS, (sheet.background as ColorDrawable).color)

        assertEquals("Approve sudo", title.text.toString())
        // Robolectric reports weight 0 for Typeface.create(..., 600). A real face is semibold, not bold.
        assertNotEquals(Typeface.BOLD, title.typeface.style)
        assertTrue(title.typeface.weight == 600 || title.typeface.weight == 0)
        assertEquals(0, (title.layoutParams as LinearLayout.LayoutParams).topMargin)

        assertEquals("48", code.text.toString())
        assertEquals(Typeface.MONOSPACE, code.typeface)
        assertEquals(32f, code.textSize)
        assertEquals(0f, code.letterSpacing)
        assertEquals(Gravity.CENTER_HORIZONTAL, code.gravity and Gravity.HORIZONTAL_GRAVITY_MASK)
        assertEquals(LinearLayout.LayoutParams.MATCH_PARENT, code.layoutParams.width)
        assertEquals(gap, (code.layoutParams as LinearLayout.LayoutParams).topMargin)

        assertEquals("Match this code on the Mac. AppShare does not type the Mac password.", body.text.toString())
        assertEquals(17f, body.textSize)
        assertEquals(DesignTokens.Neutral.SUPPORTING, body.currentTextColor)

        assertEquals("Approve with fingerprint", approve.text.toString())
        assertEquals(DesignTokens.Neutral.ON_ACTION, approve.currentTextColor)
        val radius = DesignTokens.Layout.CONTROL_RADIUS_DP * activity.resources.displayMetrics.density
        assertEquals(DesignTokens.Neutral.ACTION, (approve.background as GradientDrawable).color!!.defaultColor)
        assertEquals(radius, (approve.background as GradientDrawable).cornerRadius)
        assertTrue(strokeWidth(approve.background as GradientDrawable) <= 0)
        assertTrue(approve.hasOnClickListeners())

        assertEquals("Use Mac Password", password.text.toString())
        assertEquals(DesignTokens.Neutral.TEXT, password.currentTextColor)
        assertEquals(Color.TRANSPARENT, (password.background as GradientDrawable).color!!.defaultColor)
        assertEquals(radius, (password.background as GradientDrawable).cornerRadius)
        assertTrue(strokeWidth(password.background as GradientDrawable) >= 1)
        assertEquals(gap, (password.layoutParams as LinearLayout.LayoutParams).topMargin)
        assertEquals(LinearLayout.LayoutParams.MATCH_PARENT, password.layoutParams.width)

        password.performClick()
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(1, declined)
        assertFalse(dialog.isShowing)
    }

    private fun strokeWidth(drawable: GradientDrawable): Int {
        val state = GradientDrawable::class.java.getDeclaredField("mGradientState").apply { isAccessible = true }.get(drawable)
        return state.javaClass.getDeclaredField("mStrokeWidth").apply { isAccessible = true }.getInt(state)
    }
}
