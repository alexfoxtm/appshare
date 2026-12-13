package sill.android

import android.app.Activity
import android.content.res.Configuration
import android.content.res.Resources
import android.graphics.Rect
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.os.Looper
import android.view.View
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.core.view.descendants
import androidx.window.layout.FoldingFeature
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/** The connect column is rebuilt when the hinge moves. Scroll and focus have to come with it. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], manifest = Config.NONE, qualifiers = "ldltr-w1080dp-h1800dp-mdpi")
class DiscoveryScaffoldTest {
    @Test fun resizingKeepsTheListScrollAndTheFocusedRow() {
        val harness = Harness()
        val row = harness.row(12)
        harness.show(1080, 1800)
        val before = harness.scrollOf(harness.scaffold.column)
        before.scrollTo(0, 800)
        assertEquals(800, before.scrollY)
        assertTrue(row.requestFocus())

        harness.show(1000, 1700)
        val after = harness.scrollOf(harness.scaffold.column)
        assertNotSame(before, after)
        assertEquals(800, after.scrollY)
        assertSame(row, harness.scaffold.column.findFocus())
    }

    @Test fun tabletopSplitKeepsTheListScrollOnTheUpperPage() {
        val harness = Harness()
        harness.show(800, 1800)
        val before = harness.scrollOf(harness.scaffold.column)
        before.scrollTo(0, 500)
        assertEquals(500, before.scrollY)

        harness.hinge(tabletop(Rect(0, 900, 800, 940)))
        harness.place()
        harness.layout()
        val upper = harness.scrollOf(harness.scaffold.column)
        val lower = harness.scrollOf(harness.scaffold.footer)
        assertNotSame(before, upper)
        assertNotSame(upper, lower)
        assertEquals(500, upper.scrollY)
        assertEquals(0, lower.scrollY)
    }

    @Test fun tabletopFoldKeepsTheListScrollAndAFocusedFooterRow() {
        val harness = Harness()
        val footerRow = harness.footerRow().apply {
            isFocusable = true
            isFocusableInTouchMode = true
        }
        harness.show(800, 1800)
        assertTrue(footerRow.requestFocus())
        val before = harness.scrollOf(harness.scaffold.column)
        before.scrollTo(0, 500)
        assertEquals(500, before.scrollY)
        assertSame(footerRow, harness.scaffold.footer.findFocus())

        harness.hinge(tabletop(Rect(0, 900, 800, 940)))
        harness.place()
        harness.layout()
        val upper = harness.scrollOf(harness.scaffold.column)
        val lower = harness.scrollOf(harness.scaffold.footer)
        assertNotSame(before, upper)
        assertNotSame(upper, lower)
        assertEquals(500, upper.scrollY)
        assertSame(footerRow, harness.scaffold.footer.findFocus())
    }

    @Test fun tabletopResizeKeepsBothScrollsAndPhoneWithoutHingeStaysOneScroll() {
        val harness = Harness()
        repeat(20) { index ->
            harness.scaffold.footer.addView(TextView(harness.activity).apply {
                text = "Footer $index"
                isFocusable = true
                isFocusableInTouchMode = true
                layoutParams = LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 100)
            })
        }
        harness.show(800, 1800)
        harness.hinge(tabletop(Rect(0, 900, 800, 940)))
        harness.place()
        harness.layout()
        val upperBefore = harness.scrollOf(harness.scaffold.column)
        val lowerBefore = harness.scrollOf(harness.scaffold.footer)
        upperBefore.scrollTo(0, 400)
        lowerBefore.scrollTo(0, 300)
        assertEquals(400, upperBefore.scrollY)
        assertEquals(300, lowerBefore.scrollY)

        harness.hinge(tabletop(Rect(0, 860, 800, 900)))
        harness.place()
        harness.layout()
        val upperAfter = harness.scrollOf(harness.scaffold.column)
        val lowerAfter = harness.scrollOf(harness.scaffold.footer)
        assertNotSame(upperBefore, upperAfter)
        assertNotSame(lowerBefore, lowerAfter)
        assertEquals(400, upperAfter.scrollY)
        assertEquals(300, lowerAfter.scrollY)

        harness.hinge(null)
        harness.show(390, 844)
        val phoneColumn = harness.scrollOf(harness.scaffold.column)
        val phoneFooter = harness.scrollOf(harness.scaffold.footer)
        assertSame(phoneColumn, phoneFooter)
        assertEquals(400, phoneColumn.scrollY)
    }

    @Test fun productionWidthChangeAndConfigurationRepopulationKeepRowFocus() {
        val activity = Robolectric.buildActivity(ChooserTestActivity::class.java).setup().get().apply {
            setTheme(android.R.style.Theme_Material_NoActionBar)
        }
        val outer = FrameLayout(activity)
        val host = FrameLayout(activity)
        activity.setContentView(outer)
        outer.addView(host)
        val scaffold = DiscoveryScaffold(activity)
        var model = ChooserFixture.onePairedSignedOut().copy(
            caps = setOf("macs"),
            macs = (0..29).map { ChooserEntry("Mac $it", "Paired") },
        )
        var appliedWidth = 0
        fun render(width: Int) {
            ChooserScreen.populate(scaffold.column, scaffold.footer, model, width, 1f, 1f, width < 480)
        }
        scaffold.onConfigured = {
            if (appliedWidth > 0) render(appliedWidth)
        }
        scaffold.onPlaced = { place ->
            if (appliedWidth != place.columnWidth) {
                appliedWidth = place.columnWidth
                render(appliedWidth)
            }
        }
        host.addView(scaffold, FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT))
        fun layout(w: Int, h: Int) {
            host.layoutParams = FrameLayout.LayoutParams(w, h)
            repeat(5) {
                outer.measure(
                    View.MeasureSpec.makeMeasureSpec(900, View.MeasureSpec.EXACTLY),
                    View.MeasureSpec.makeMeasureSpec(950, View.MeasureSpec.EXACTLY),
                )
                outer.layout(0, 0, 900, 950)
                shadowOf(Looper.getMainLooper()).idle()
            }
        }
        fun mac12(): View = scaffold.column.descendants.first { it.contentDescription?.startsWith("Mac 12,") == true }

        // 1. Fold narrows column from 750 to 390 dp: onPlaced repopulates via ChooserScreen.populate.
        layout(750, 800)
        val wideRow = mac12()
        wideRow.isFocusableInTouchMode = true
        assertTrue(wideRow.requestFocus())
        layout(390, 800)
        val narrowRow = mac12()
        assertFalse("production onPlaced replaces the old row", wideRow.isAttachedToWindow)
        assertTrue("replacement Mac 12 row must keep focus across width change", narrowRow.hasFocus())
        assertEquals("Mac 12, Paired", scaffold.findFocus()?.contentDescription)

        // 2. Configuration change repopulates via onConfigured before place() runs, then unfolds to 750 dp.
        scaffold.dispatchConfigurationChanged(Configuration(activity.resources.configuration))
        layout(750, 800)
        val restoredAfterConfig = mac12()
        assertTrue("Mac 12 must keep focus across onConfigurationChanged + unfold", restoredAfterConfig.hasFocus())
        assertEquals("Mac 12, Paired", scaffold.findFocus()?.contentDescription)

        // 3. Tile mode -> narrow fold repopulates tiles into 1 column and keeps Mac 12 focus.
        model = model.copy(tiles = true)
        render(appliedWidth)
        val tileRow = mac12()
        tileRow.isFocusableInTouchMode = true
        assertTrue(tileRow.requestFocus())
        layout(390, 800)
        assertTrue("Mac 12 tile must keep focus across fold", mac12().hasFocus())
        assertEquals("Mac 12, Paired", scaffold.findFocus()?.contentDescription)
    }

    private class Harness {
        val activity = Robolectric.buildActivity(Activity::class.java).setup().get().apply {
            setTheme(android.R.style.Theme_Material_NoActionBar)
        }
        val root = FrameLayout(activity)
        val scaffold = DiscoveryScaffold(activity)

        init {
            activity.setContentView(root)
            repeat(30) { index ->
                scaffold.column.addView(TextView(activity).apply {
                    text = "Row $index"
                    isFocusable = true
                    isFocusableInTouchMode = true
                    layoutParams = LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 100)
                })
            }
            scaffold.footer.addView(TextView(activity).apply {
                text = "Add a Mac…"
                layoutParams = LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 100)
            })
        }

        fun row(index: Int): TextView = scaffold.column.getChildAt(index) as TextView

        fun footerRow(): TextView = scaffold.footer.getChildAt(0) as TextView

        /** Mounts the column at [width] by [height] and lets the posted placement build its scroll. */
        fun show(width: Int, height: Int) {
            if (scaffold.parent == null) {
                root.addView(scaffold, FrameLayout.LayoutParams(width, height))
            } else {
                scaffold.layoutParams.width = width
                scaffold.layoutParams.height = height
            }
            layout()
            shadowOf(Looper.getMainLooper()).idle()
            layout()
        }

        fun layout() {
            root.forceLayout()
            scaffold.forceLayout()
            root.measure(
                View.MeasureSpec.makeMeasureSpec(1080, View.MeasureSpec.EXACTLY),
                View.MeasureSpec.makeMeasureSpec(1800, View.MeasureSpec.EXACTLY),
            )
            root.layout(0, 0, 1080, 1800)
        }

        fun scrollOf(child: View): ScrollView {
            var parent = child.parent
            while (parent is View) {
                if (parent is ScrollView) return parent
                parent = parent.parent
            }
            error("no scroll ancestor")
        }

        fun hinge(feature: FoldingFeature?) {
            val field = DiscoveryScaffold::class.java.getDeclaredField("feature")
            field.isAccessible = true
            field.set(scaffold, feature)
        }

        fun place() {
            val method = DiscoveryScaffold::class.java.getDeclaredMethod("place")
            method.isAccessible = true
            method.invoke(scaffold)
        }
    }
}

private class ChooserTestActivity : Activity() {
    private var wrappedResources: Resources? = null

    @Suppress("DEPRECATION")
    override fun getResources(): Resources {
        val base = super.getResources()
        return wrappedResources ?: object : Resources(base.assets, base.displayMetrics, base.configuration) {
            override fun getDrawable(id: Int, theme: Theme?): Drawable =
                if (id == R.drawable.ic_appshare_network) GradientDrawable() else base.getDrawable(id, theme)
        }.also { wrappedResources = it }
    }
}

private fun tabletop(crease: Rect) = object : FoldingFeature {
    override val bounds = crease
    override val isSeparating = true
    override val occlusionType = FoldingFeature.OcclusionType.FULL
    override val orientation = FoldingFeature.Orientation.HORIZONTAL
    override val state = FoldingFeature.State.HALF_OPENED
}
