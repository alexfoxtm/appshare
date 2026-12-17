package sill.android

import android.app.Activity
import android.view.View
import android.widget.Button
import android.widget.LinearLayout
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
class WindowSearchChipsTest {
    private val activity = Robolectric.buildActivity(Activity::class.java).setup().get().apply {
        setTheme(android.R.style.Theme_Material_NoActionBar)
    }

    @Test fun countsAllWindowsThenEachApp() {
        val chips = WindowSearchChips.chips(sample(), "")
        assertEquals(listOf("All 12", "Notes 9", "Safari 3"), chips.map { it.label })
        assertEquals(listOf(null, "id:notes", "id:safari"), chips.map { it.key })
        assertEquals("All apps, 12 windows", chips.first().contentDescription)
        assertEquals("Filter by Safari, 3 windows", chips.last().contentDescription)
        assertEquals("filter:", chips.first().focusId)
        assertEquals("filter:id:safari", chips.last().focusId)
    }

    @Test fun draftKeepsAnAppWhoseNameMatchesAndAWindowWhoseTitleMatches() {
        assertEquals(listOf("All 9", "Notes 9"), WindowSearchChips.chips(sample(), "notes").map { it.label })
        assertEquals(listOf("All 3", "Safari 3"), WindowSearchChips.chips(sample(), "tab").map { it.label })
        assertEquals(
            listOf("All 1", "Mail 1"),
            WindowSearchChips.chips(sample() + mail(), "inbox").map { it.label },
        )
    }

    @Test fun echoedMacQueryIsNotFilteredAgain() {
        val chips = WindowSearchChips.chips(sample(), draft = "tab", echoedQuery = "tab")
        assertEquals(listOf("All 12", "Notes 9", "Safari 3"), chips.map { it.label })
        assertEquals(listOf("All 3", "Safari 3"), WindowSearchChips.chips(sample(), draft = "tab", echoedQuery = "Tab").map { it.label })
    }

    @Test fun appOnlyRowsDoNotBecomeChips() {
        val finder = WindowPicker.AppGroup("id:finder", "Finder", listOf(
            WindowPicker.Choice("finder", "Finder", "Finder", kind = WindowPicker.APP_KIND),
        ))
        assertEquals(listOf("All 12", "Notes 9", "Safari 3"), WindowSearchChips.chips(sample() + finder, "").map { it.label })
        assertTrue(WindowSearchChips.chips(listOf(finder), "").isEmpty())
        assertTrue(WindowSearchChips.chips(sample(), "", galleryOnly = true).isEmpty())
    }

    @Test fun oneWindowUsesTheSingularDescription() {
        val safari = WindowPicker.AppGroup("id:safari", "Safari", listOf(window("s1", "Safari", "Tab", "safari")))
        val chips = WindowSearchChips.chips(listOf(safari), "")
        assertEquals("All apps, 1 window", chips.first().contentDescription)
        assertEquals("Filter by Safari, 1 window", chips.last().contentDescription)
    }

    @Test fun noMatchQuotesTheDraftAndStaysQuietWithoutAFilter() {
        assertEquals("No windows match \"zzz\"", WindowSearchChips.noMatchText("  zzz "))
        assertEquals("No windows match", WindowSearchChips.noMatchText("   "))
        assertTrue(WindowSearchChips.showsNoMatch(sample(), "zzz"))
        assertFalse(WindowSearchChips.showsNoMatch(sample(), ""))
        assertFalse(WindowSearchChips.showsNoMatch(sample(), "   "))
        assertFalse(WindowSearchChips.showsNoMatch(sample(), "tab"))
        assertTrue(WindowSearchChips.showsNoMatch(sample(), "", selectedKey = "missing"))
        assertFalse(WindowSearchChips.showsNoMatch(sample(), "zzz", galleryOnly = true))
        assertEquals(0, WindowSearchChips.windowCount(sample(), "zzz"))
        assertEquals(3, WindowSearchChips.windowCount(sample(), "tab", selectedKey = "id:safari"))
    }

    @Test fun clearShowsOnlyWhileTheDraftIsNonEmpty() {
        assertFalse(WindowSearchChips.showsClear(""))
        assertTrue(WindowSearchChips.showsClear(" "))
        assertTrue(WindowSearchChips.showsClear("Saf"))
    }

    @Test fun railSelectsAnAppAndDoesNotRepeatTheCurrentChip() {
        val chips = WindowSearchChips.chips(sample(), "")
        val selected = mutableListOf<String?>()
        val rail = WindowSearchChips.rail(activity, chips, selectedKey = null) { selected.add(it) }
        val buttons = buttons(rail)
        assertEquals(listOf("All 12", "Notes 9", "Safari 3"), buttons.map { it.text.toString() })
        assertTrue(buttons.first().isSelected)
        buttons.last().performClick()
        buttons.first().performClick()
        assertEquals(listOf("id:safari"), selected)

        val again = WindowSearchChips.rail(activity, chips, selectedKey = "id:safari") { selected.add(it) }
        val selectedButtons = buttons(again)
        assertTrue(selectedButtons.last().isSelected)
        selectedButtons.last().performClick()
        selectedButtons.first().performClick()
        assertEquals(listOf("id:safari", null), selected)
        assertNull(WindowSearchChips.rail(activity, emptyList(), null) {})
    }

    @Test fun disabledRailDoesNotSelect() {
        var calls = 0
        val rail = WindowSearchChips.rail(activity, WindowSearchChips.chips(sample(), ""), null, enabled = false) { calls++ }
        val button = buttons(rail).last()
        assertFalse(button.isEnabled)
        button.performClick()
        assertEquals(0, calls)
    }

    @Test fun clearAndNoMatchViewsUseThePickerCopy() {
        var cleared = 0
        val hidden = WindowSearchChips.clearButton(activity, "") { cleared++ }
        assertEquals(View.GONE, hidden.visibility)
        val shown = WindowSearchChips.clearButton(activity, "Saf") { cleared++ }
        assertEquals(View.VISIBLE, shown.visibility)
        assertEquals("Clear search", shown.contentDescription)
        shown.performClick()
        assertEquals(1, cleared)

        val empty = WindowSearchChips.noMatch(activity, "  Safari ")
        assertEquals("No windows match \"Safari\"", empty.text.toString())
        assertEquals(empty.text.toString(), empty.contentDescription)
    }

    private fun buttons(rail: android.widget.HorizontalScrollView?): List<Button> {
        val row = rail!!.getChildAt(0) as LinearLayout
        return (0 until row.childCount).map { row.getChildAt(it) as Button }
    }

    private fun sample(): List<WindowPicker.AppGroup> = listOf(
        WindowPicker.AppGroup("id:notes", "Notes", (1..9).map { window("n$it", "Notes", "Note $it", "notes") }),
        WindowPicker.AppGroup("id:safari", "Safari", (1..3).map { window("s$it", "Safari", "Tab $it", "safari") }),
    )

    private fun mail(): WindowPicker.AppGroup = WindowPicker.AppGroup("id:mail", "Mail", listOf(
        window("m1", "Mail", "Inbox", "mail"),
    ))

    private fun window(id: String, app: String, title: String, appID: String, kind: String = WindowPicker.WINDOW_KIND) =
        WindowPicker.Choice(id, app, title, appID = appID, kind = kind)
}
