package sill.android

import android.app.Activity
import android.graphics.drawable.GradientDrawable
import android.widget.LinearLayout
import android.widget.TextView
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import sill.protocol.WindowPicker

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], manifest = Config.NONE)
class HiddenWindowPillTest {
    private val activity = Robolectric.buildActivity(Activity::class.java).setup().get()

    @Test fun minimizedAndOffScreenWindowsTakeThePill() {
        val minimized = window("11111111-1111-4111-8111-111111111111", "Agenda", "Minimized")
        val otherSpace = window("22222222-2222-4222-8222-222222222222", "Agenda copy", "Off-screen")
        val visible = window("33333333-3333-4333-8333-333333333333", "Inbox", null)
        val hiddenApp = WindowPicker.Choice(
            "44444444-4444-4444-8444-444444444444", "Notes", "Hidden app",
            kind = WindowPicker.APP_KIND, detail = "Hidden",
        )
        val cleaned = minimized.copy(detailMatchesWire = false)

        assertTrue(HiddenWindowPill.applies(minimized))
        assertTrue(HiddenWindowPill.applies(otherSpace))
        assertFalse(HiddenWindowPill.applies(visible))
        assertFalse(HiddenWindowPill.applies(hiddenApp))
        assertFalse(HiddenWindowPill.applies(cleaned))
        assertFalse(HiddenWindowPill.applies(minimized, galleryOnly = true))
        assertFalse(HiddenWindowPill.applies(minimized.copy(detail = "Minimized ")))
        assertEquals("Agenda", minimized.rowTitle())
        assertEquals("Agenda copy", otherSpace.rowTitle())
        assertEquals("Hidden, Brings this window forward and shows it", HiddenWindowPill.spoken(minimized))
        assertNull(HiddenWindowPill.spoken(visible))
    }

    @Test fun titledMinimizedAndOtherSpaceRowsStay() {
        val titledMinimized = window("11111111-1111-4111-8111-111111111111", "Agenda", "Minimized")
        val otherSpace = window("22222222-2222-4222-8222-222222222222", "Standup", "Off-screen")
        val visible = window("33333333-3333-4333-8333-333333333333", "Inbox", null)
        val rows = listOf(titledMinimized, otherSpace, visible)

        assertEquals(rows, HiddenWindowPill.kept(rows))
        assertEquals(listOf("Agenda", "Standup", "Inbox"), HiddenWindowPill.kept(rows).map { it.rowTitle() })
    }

    @Test fun theListShowsThePillAndTheRowStillChoosesThatWindow() {
        val titledMinimized = window("11111111-1111-4111-8111-111111111111", "Agenda", "Minimized")
        val otherSpace = window("22222222-2222-4222-8222-222222222222", "Standup", "Off-screen")
        val visible = window("33333333-3333-4333-8333-333333333333", "Inbox", null)
        val picked = mutableListOf<String>()
        val list = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }

        for (choice in HiddenWindowPill.kept(listOf(titledMinimized, otherSpace, visible))) {
            val row = LinearLayout(activity).apply {
                orientation = LinearLayout.HORIZONTAL
                isClickable = true
                setOnClickListener { picked.add(choice.id) }
                contentDescription = listOfNotNull(choice.rowTitle(), choice.detail, HiddenWindowPill.spoken(choice))
                    .joinToString(", ")
            }
            val labels = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
            labels.addView(TextView(activity).apply { text = choice.rowTitle() })
            HiddenWindowPill.show(labels, choice)
            row.addView(labels)
            list.addView(row)
        }

        assertEquals(3, list.childCount)
        assertEquals(listOf("Agenda", "Standup", "Inbox"), titles(list))
        assertEquals(listOf(1, 1, 0), pillCounts(list))
        list.getChildAt(0).performClick()
        list.getChildAt(1).performClick()
        assertEquals(listOf(titledMinimized.id, otherSpace.id), picked)
        val pill = pill(list.getChildAt(0) as LinearLayout)
        assertEquals(HiddenWindowPill.LABEL, pill.text.toString())
        assertFalse(pill.isClickable)
        assertTrue(pill.background is GradientDrawable)
        pill.performClick()
        assertEquals(listOf(titledMinimized.id, otherSpace.id), picked)
    }

    private fun titles(list: LinearLayout): List<String> = (0 until list.childCount).map { index ->
        val labels = (list.getChildAt(index) as LinearLayout).getChildAt(0) as LinearLayout
        (labels.getChildAt(0) as TextView).text.toString()
    }

    private fun pillCounts(list: LinearLayout): List<Int> = (0 until list.childCount).map { index ->
        val labels = (list.getChildAt(index) as LinearLayout).getChildAt(0) as LinearLayout
        (0 until labels.childCount).count { labels.getChildAt(it) is TextView && (labels.getChildAt(it) as TextView).text == HiddenWindowPill.LABEL }
    }

    private fun pill(row: LinearLayout): TextView {
        val labels = row.getChildAt(0) as LinearLayout
        return (1 until labels.childCount).map { labels.getChildAt(it) }.filterIsInstance<TextView>()
            .single { it.text == HiddenWindowPill.LABEL }
    }

    private fun window(id: String, title: String, detail: String?) = WindowPicker.Choice(
        id, "Notes", title, kind = WindowPicker.WINDOW_KIND, detail = detail,
    )
}
