package sill.android

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.DesignTokens
import sill.protocol.Json
import sill.protocol.WindowPicker

class PickerCardBoardTest {
    private fun window(id: String, app: String, title: String, detail: String? = null) =
        WindowPicker.Choice(id, app, title, kind = WindowPicker.WINDOW_KIND, detail = detail)

    private fun input(
        choices: List<WindowPicker.Choice>,
        query: String = "",
        phase: WindowPicker.Phase = WindowPicker.Phase.READY,
        installed: Boolean = false,
        searching: Boolean = false,
        failure: String? = null,
        note: String? = null,
    ) = PickerCardBoard.Input(phase, choices, query, installed, searching, failure, "offer", note)

    @Test fun galaxyAppsRowsMatchTheIphoneCardSize() {
        val gutters = DesignTokens.Layout.GUTTER_DP * 2
        assertEquals(44, PickerCardBoard.Chrome.COMPACT_ROW_DP)
        assertEquals(2, PickerCardBoard.compactRowColumns(752 - gutters))
        assertEquals(1, PickerCardBoard.compactRowColumns(360 - gutters))
        assertEquals(12, PickerCardBoard.Chrome.GRID_GAP_DP)
    }

    @Test fun columnsFollowTheIphoneBreaksAndRefreshAfterFourSeconds() {
        assertEquals(1, PickerCardBoard.columnCount(339))
        assertEquals(2, PickerCardBoard.columnCount(340))
        assertEquals(2, PickerCardBoard.columnCount(360))
        assertEquals(2, PickerCardBoard.columnCount(519))
        assertEquals(3, PickerCardBoard.columnCount(520))
        assertEquals(3, PickerCardBoard.columnCount(600))
        assertEquals(3, PickerCardBoard.columnCount(739))
        assertEquals(4, PickerCardBoard.columnCount(740))
        assertEquals(4, PickerCardBoard.columnCount(979))
        assertEquals(5, PickerCardBoard.columnCount(980))
        assertEquals(5, PickerCardBoard.columnCount(1199))
        assertEquals(6, PickerCardBoard.columnCount(1200))
        val activity = Any()
        assertFalse(PickerCardBoard.showsCancel(inline = true))
        assertTrue(PickerCardBoard.showsCancel(inline = false))
        assertFalse(PickerCardBoard.hostedInline(null, activity))
        assertTrue(PickerCardBoard.hostedInline(activity, activity))
        assertFalse(PickerCardBoard.hostedInline(Any(), activity))
        assertEquals(1, PickerCardBoard.rowColumns(360))
        assertEquals(2, PickerCardBoard.rowColumns(800))
        assertEquals(3, PickerCardBoard.rowColumns(1024))
        assertEquals(720, PickerCardBoard.THUMBNAIL_LONG_SIDE)
        assertFalse(PickerCardBoard.refreshDue(windowsVisible = true, nowMs = 3_999L, armedAtMs = 0L))
        assertFalse(PickerCardBoard.refreshDue(windowsVisible = false, nowMs = 4_000L, armedAtMs = 1L))
        assertFalse(PickerCardBoard.refreshDue(windowsVisible = true, nowMs = 4_999L, armedAtMs = 1_000L))
        assertTrue(PickerCardBoard.refreshDue(windowsVisible = true, nowMs = 5_000L, armedAtMs = 1_000L))
        assertEquals(4_000L, PickerCardBoard.REFRESH_MS)
    }

    @Test fun windowsSegmentListsThumbnailCardsAndHidesNothingFromTheAppRowNames() {
        val board = PickerCardBoard.arrange(
            PickerCardBoard.Segment.WINDOWS,
            input(listOf(
                window("w1", "Safari", "Inbox"),
                window("w2", "Safari", "Draft", detail = "Minimized"),
                WindowPicker.Choice("inst", "Mail", "Mail", kind = WindowPicker.INSTALLED_KIND),
            )),
        )
        assertEquals(listOf("w1", "w2"), board.windows.map { it.id })
        assertEquals("Window card Inbox, Safari", board.windows[0].spoken)
        assertTrue(board.windows[0].acceptsThumbnail)
        assertTrue(board.windows[1].hidden)
        assertEquals("Minimized", board.windows[1].marker)
        assertEquals("Minimized · Safari", board.windows[1].subtitle)
        assertFalse(board.windows[0].spoken.startsWith("Safari,"))
        assertEquals(listOf("w1"), board.openNow.map { it.id })
        assertEquals("Open now Safari", board.openNow[0].spoken)
        assertEquals(listOf("inst"), board.allApps.map { it.id })
        assertNull(board.emptyTitle)
    }

    @Test fun appsSegmentKeepsOpenNowAboveInstalledApps() {
        val board = PickerCardBoard.arrange(
            PickerCardBoard.Segment.APPS,
            input(listOf(
                window("w1", "Notes", "Agenda"),
                WindowPicker.Choice("pages", "Pages", "Pages", kind = WindowPicker.INSTALLED_KIND),
            )),
        )
        assertEquals(PickerCardBoard.OPEN_NOW, "Open now")
        assertEquals(listOf("Notes"), board.openNow.map { it.title })
        assertEquals(PickerCardBoard.ALL_APPS, "All apps")
        assertEquals(listOf("pages"), board.allApps.map { it.id })
        assertEquals("All apps Pages", board.allApps[0].spoken)
    }

    @Test fun recordedMacAppsStayChoosableOnGalaxy() {
        // galaxy.sh supplies a fresh Swift replay. Gradle alone uses its recorded wire offer.
        val offerBytes = System.getenv("APPSHARE_RECORDED_PICKER_OFFER")?.let { File(it).readBytes() }
            ?: requireNotNull(javaClass.getResourceAsStream("/running-apps/macos-0630-offer.json")) {
                "Missing macos-0630 replay offer on the unit-test classpath"
            }.use { it.readBytes() }
        val offer = requireNotNull(WindowPicker.parse(Json.parseObject(offerBytes))) {
            "Invalid macos-0630 replay offer"
        }
        assertEquals(WindowPicker.Phase.READY, offer.phase)
        val board = PickerCardBoard.arrange(PickerCardBoard.Segment.APPS, input(offer.choices))
        val expectedApps = setOf(
            "Activity Monitor", "Astropad Workbench", "Calendar", "Claude", "Claude (2)", "Favro", "Finder",
            "Google Chrome", "Grok Bot", "Mail", "Obsidian", "Orca", "Safari", "Slack", "T3 Code (Nightly)",
            "Tailscale", "Wake", "Zoom", "iTerm2",
        )
        val missingApps = expectedApps - board.openNow.map { it.title }.toSet()
        assertTrue("Missing running apps: $missingApps", missingApps.isEmpty())
        assertEquals(expectedApps.size, board.openNow.size)
        assertEquals(11, board.windows.size)

        val rowsByName = board.openNow.associateBy { it.title }
        val choicesById = offer.choices.associateBy { it.id }
        for (name in listOf("Calendar", "Finder", "Google Chrome", "Orca", "Wake", "Mail")) {
            val row = rowsByName.getValue(name)
            assertEquals(WindowPicker.APP_KIND, choicesById.getValue(row.id).kind)
            assertEquals(0, row.windowCount)
            assertEquals(if (name == "Mail") "Hidden" else "", row.subtitle)
            assertEquals(name == "Mail", row.hidden)
        }
        for ((name, count) in mapOf("Grok Bot" to 1, "Obsidian" to 3, "T3 Code (Nightly)" to 1)) {
            val row = rowsByName.getValue(name)
            assertEquals(count, row.windowCount)
            assertEquals("Off-screen", choicesById.getValue(row.id).detail)
        }
        assertEquals("Minimized", choicesById.getValue(rowsByName.getValue("Activity Monitor").id).detail)
        assertTrue(board.allApps.isEmpty())

        val finder = choicesById.getValue(rowsByName.getValue("Finder").id)
        val noWindows = PickerCardBoard.arrange(PickerCardBoard.Segment.WINDOWS, input(listOf(finder)))
        assertEquals(PickerCardBoard.EMPTY_TITLE, noWindows.emptyTitle)
        assertTrue(noWindows.windows.isEmpty())
    }

    @Test fun typingFiltersCardsAndAnEmptyWindowGridSaysSo() {
        val choices = listOf(window("w1", "Safari", "Inbox"), window("w2", "Notes", "Agenda"))
        val matched = PickerCardBoard.arrange(PickerCardBoard.Segment.WINDOWS, input(choices, query = "age"))
        assertEquals(listOf("w2"), matched.windows.map { it.id })
        val none = PickerCardBoard.arrange(PickerCardBoard.Segment.WINDOWS, input(choices, query = "zzz"))
        assertEquals("No windows match “zzz”", none.emptyTitle)
        val empty = PickerCardBoard.arrange(PickerCardBoard.Segment.WINDOWS, input(emptyList()))
        assertEquals(PickerCardBoard.EMPTY_TITLE, empty.emptyTitle)
        assertEquals(PickerCardBoard.EMPTY_DETAIL, empty.emptyDetail)
        assertEquals("No windows to show", empty.emptyTitle)
        assertEquals("Allow Screen Recording for AppShare on the Mac, then tap Refresh.", empty.emptyDetail)
        assertEquals("Nothing is open right now.", PickerCardBoard.EMPTY_OPEN_NOW)
        assertEquals("No apps to show", PickerCardBoard.EMPTY_APPS)
        val noted = PickerCardBoard.arrange(
            PickerCardBoard.Segment.WINDOWS,
            input(emptyList(), note = "Allow Screen Recording on the Mac."),
        )
        assertEquals("Allow Screen Recording on the Mac.", noted.emptyDetail)
    }

    @Test fun windowsStayPerWindowAndAppsCollapseToACount() {
        val claude = listOf(
            window("c1", "Claude", "One"),
            window("c2", "Claude", "Two", detail = "Minimized"),
        )
        val windows = PickerCardBoard.arrange(PickerCardBoard.Segment.WINDOWS, input(claude))
        assertEquals(listOf("c1", "c2"), windows.windows.map { it.id })
        assertEquals(listOf(1, 1), windows.windows.map { it.windowCount })
        assertTrue(windows.windows.all { it.acceptsThumbnail })
        assertEquals("window-card", PickerCardBoard.placement(PickerCardBoard.Segment.WINDOWS, hasThumbnail = true))
        assertEquals("compact-row", PickerCardBoard.placement(PickerCardBoard.Segment.WINDOWS, hasThumbnail = false))
        val apps = PickerCardBoard.arrange(PickerCardBoard.Segment.APPS, input(claude))
        assertEquals(listOf("Claude"), apps.openNow.map { it.title })
        assertEquals(2, apps.openNow[0].windowCount)
        assertEquals("2 windows", apps.openNow[0].subtitle)
        assertFalse(apps.openNow[0].acceptsThumbnail)
        assertEquals("compact-row", PickerCardBoard.placement(PickerCardBoard.Segment.APPS, hasThumbnail = true))
    }

    @Test fun cardChromeMatchesTheIphonePicker() {
        with(PickerCardBoard.Chrome) {
            assertEquals(12, GRID_GAP_DP)
            assertEquals(16, PAGE_INSET_DP)
            assertEquals(16, CARD_RADIUS_DP)
            assertEquals(1, CARD_STROKE_DP)
            assertEquals(8, CARD_PADDING_DP)
            assertEquals(10, THUMB_RADIUS_DP)
            assertEquals(160, THUMB_WIDTH)
            assertEquals(104, THUMB_HEIGHT)
            assertEquals(15, TITLE_SP)
            assertEquals(12, DETAIL_SP)
            assertEquals(36, SEGMENT_MIN_HEIGHT_DP)
            assertEquals(4, SEGMENT_INSET_DP)
            assertEquals(12, HEADER_GAP_DP)
            assertEquals(44, ACTION_MIN_DP)
            assertEquals(0x0A0A0C, TRACK_RGB)
            assertEquals(0.45f, TRACK_ALPHA)
            assertEquals(0x78A8FF, SELECTED_RGB)
            assertEquals(0.28f, SELECTED_ALPHA)
            assertEquals(0.08f, CARD_FILL_ALPHA)
            assertEquals(0.16f, STROKE_ALPHA)
            assertEquals(0.95f, TITLE_ALPHA)
            assertEquals(0.36f, DETAIL_ALPHA)
        }
    }
}
