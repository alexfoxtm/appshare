package sill.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.Source
import sill.protocol.ViewerModes
import sill.protocol.WindowInfo
import sill.protocol.WindowList

/** The Dock's tiles and its show and hide rules (MirrorDock.kt), the same cases as the Apple check `mirror-dock`. */
class MirrorDockTest {
    private val main = "1d7c3a5e-2b4f-4c6d-8e9f-0a1b2c3d4e5f"
    private val side = "2e8d4b6f-3c5a-4d7e-9f0a-1b2c3d4e5f60"

    private fun spaces(count: Int, current: Int = 1, revision: String = "r1") =
        ViewerModes.Spaces(revision, (100 + current).toString(), (1..count).map { (100 + it).toString() })

    private fun mirror(displays: List<String> = listOf(main), shown: String = main, spaces: ViewerModes.Spaces? = null,
                       workspaces: ViewerModes.Workspaces? = null) =
        ViewerModes.Mirror(displays.mapIndexed { index, id -> ViewerModes.Display(id, "Panel ${index + 1}") }, shown,
            canControl = true, controlScope = null, spaces = spaces, workspaces = workspaces)

    private fun desktops(items: DockItems) = items.trailing.map { (it.action as DockAction.Desktop).space }

    @Test
    fun oneTilePerDesktopInMissionControlOrderNumberedFromOne() {
        for (count in listOf(1, 16, 32)) {
            val items = DockModel.mirror(mirror(spaces = spaces(count, current = count)), true, true)
            assertTrue("$count: no display tiles on one display", items.leading.isEmpty())
            assertFalse(items.divided)
            assertEquals((1..count).map { it.toString() }, items.trailing.map { it.label })
            assertEquals((1..count).map { (100 + it).toString() }, desktops(items))
            assertEquals(1, items.trailing.count { it.current })
            assertTrue(items.trailing.last().current)
            assertEquals(count.toString(), items.current?.label)
            assertTrue(items.trailing.all { it.enabled == !it.current })
            assertTrue(items.trailing.all { it.description.startsWith("Desktop ") })
        }
    }

    @Test
    fun aFullScreenAppsSpaceIsANumberedDesktopWithNoIcon() {
        val items = DockModel.mirror(mirror(spaces = spaces(3, current = 3)), true, true)
        assertEquals("3", items.trailing[2].label)
        assertNull(items.trailing[2].bundleID)
    }

    @Test
    fun withoutControlDesktopsShowButCannotAct() {
        val items = DockModel.mirror(mirror(spaces = spaces(4, current = 2)), canPickDisplay = true, canSwitchDesktop = false)
        assertEquals(4, items.trailing.size)
        assertTrue(items.trailing.none { it.enabled })
        assertTrue(items.trailing[1].current)
    }

    @Test
    fun twoDisplaysPutDisplayTilesFirstThenADividerThenTheShownDisplaysDesktops() {
        val catalog = ViewerModes.Workspaces("r1", listOf(
            ViewerModes.WorkspaceDisplay(main, "102", listOf("101", "102", "103")),
            ViewerModes.WorkspaceDisplay(side, "201", listOf("201", "202")),
        ))
        val items = DockModel.mirror(mirror(listOf(main, side), main, spaces(3, current = 2), catalog), true, true)
        assertEquals(listOf("Display 1", "Display 2"), items.leading.map { it.label })
        assertEquals(listOf(true, false), items.leading.map { it.current })
        assertEquals(listOf(false, true), items.leading.map { it.enabled })
        assertEquals(DockAction.Display(side), items.leading[1].action)
        assertEquals("Display 1, Panel 1", items.leading[0].description)
        assertTrue(items.divided)
        assertEquals(listOf("101", "102", "103"), desktops(items))
        assertTrue(items.trailing.all { (it.action as DockAction.Desktop).display == main })

        val other = DockModel.mirror(mirror(listOf(main, side), side, workspaces = catalog), true, true)
        assertEquals(listOf("201", "202"), desktops(other))
        assertTrue(other.trailing[0].current)

        val pending = DockModel.mirror(mirror(listOf(main, side), spaces = spaces(2)), canPickDisplay = false, canSwitchDesktop = true)
        assertTrue(pending.leading.none { it.enabled })
    }

    @Test
    fun theCatalogWinsAndAnOlderMacStillGetsWhatItSends() {
        val disagree = ViewerModes.Workspaces("r1", listOf(ViewerModes.WorkspaceDisplay(main, "105", listOf("104", "105"))))
        val items = DockModel.mirror(mirror(spaces = spaces(3), workspaces = disagree), true, true)
        assertEquals(listOf("104", "105"), desktops(items))
        assertTrue(items.trailing[1].current)

        assertTrue("one display, no Spaces: no Dock", DockModel.mirror(mirror(), true, true).isEmpty)
        val olderTwo = DockModel.mirror(mirror(listOf(main, side)), true, true)
        assertEquals(2, olderTwo.leading.size)
        assertTrue(olderTwo.trailing.isEmpty())
        assertFalse(olderTwo.divided)
        assertEquals(DockItems.NONE, DockModel.mirror(null, true, true))
        assertEquals(DockItems.NONE, DockModel.mirror(mirror(shown = side), true, true))
    }

    @Test
    fun aSpaceChangedOnTheMacMovesTheMarkAndKeepsTheTiles() {
        val before = DockModel.mirror(mirror(spaces = spaces(4, current = 1)), true, true)
        val after = DockModel.mirror(mirror(spaces = spaces(4, current = 3, revision = "r2")), true, true)
        assertEquals(before.tiles.map { it.key }, after.tiles.map { it.key })
        assertEquals("1", before.current?.label)
        assertEquals("3", after.current?.label)
    }

    private fun window(id: Long, title: String) = WindowInfo(id, title, "Notes", "com.apple.Notes", 800, 600)

    private fun list(windows: List<WindowInfo>, active: Source, scoped: Boolean = true, switch: String? = "scope") =
        WindowList("Mac", windows, active, null, null, null, null, null, scopedWindow = scoped, scopedWindowSwitch = switch)

    @Test
    fun windowsModeListsTheSharedAppsWindowsThenThePicker() {
        val many = listOf(window(9, "Groceries"), window(3, "A very long window title that keeps going"), window(5, "  "))
        val items = DockModel.windows(list(many, Source.Window(5)), canSwitch = true, canPick = true)
        assertEquals(listOf(3L, 5L, 9L), items.leading.map { (it.action as DockAction.Window).id })
        assertEquals(listOf(false, true, false), items.leading.map { it.current })
        assertEquals(listOf(true, false, true), items.leading.map { it.enabled })
        assertTrue(items.leading.all { it.bundleID == "com.apple.Notes" })
        assertEquals(DockModel.SHORT_TITLE, items.leading[0].label.length)
        assertTrue(items.leading[0].label.endsWith("…"))
        assertEquals("Notes, A very long window title that keeps going", items.leading[0].description)
        assertEquals("Untitled Window", items.leading[1].label)
        assertEquals(listOf<DockAction>(DockAction.OtherApps), items.trailing.map { it.action })
        assertTrue(items.trailing.single().enabled)
        assertTrue(items.divided)
        assertEquals(DockAction.Window(5), items.current?.action)

        val one = DockModel.windows(list(listOf(window(4, "Only")), Source.Window(4)), true, true)
        assertEquals(1, one.leading.size)
        assertTrue(one.leading[0].current && !one.leading[0].enabled)
        assertEquals(1, one.trailing.size)

        val older = DockModel.windows(list(many, Source.Window(3), switch = null), canSwitch = false, canPick = true)
        assertEquals(3, older.leading.size)
        assertTrue(older.leading.none { it.enabled })
        assertTrue(older.trailing.single().enabled)
        assertFalse(DockModel.windows(list(many, Source.Window(3)), true, canPick = false).trailing.single().enabled)

        assertEquals("the shown window closed", DockItems.NONE,
            DockModel.windows(list(listOf(window(9, "Groceries")), Source.Window(5)), true, true))
        assertEquals(DockItems.NONE, DockModel.windows(list(many, Source.Window(5), scoped = false), true, true))
        assertEquals(DockItems.NONE, DockModel.windows(list(many, Source.Desktop), true, true))
        assertEquals("Short", DockModel.short("Short"))
    }

    @Test
    fun theDockHidesAfterThreeSecondsAPickOrATapOutsideAndTheHandleFades() {
        var dock = DockPresence()
        assertFalse(dock.shown)
        assertFalse(dock.handleVisible(0, assistive = false))
        dock = dock.touchedScreen(0)
        assertTrue(dock.handleVisible(3_900, false))
        assertFalse(dock.handleVisible(4_100, false))
        assertTrue("TalkBack keeps the handle", dock.handleVisible(100_000, assistive = true))
        assertFalse(dock.wantsScreenTouch(500))
        assertTrue(dock.wantsScreenTouch(1_500))

        dock = dock.reveal(10_000)
        assertTrue(dock.shown)
        assertFalse(dock.handleVisible(10_000, true))
        assertEquals(13_000L, dock.nextChange(10_000))
        dock = dock.tick(12_900)
        assertTrue(dock.shown)
        assertFalse(dock.wantsDockTouch(10_100))
        assertTrue(dock.wantsDockTouch(10_300))
        dock = dock.touchedDock(12_000).tick(14_900)
        assertTrue("a touch on it restarts the 3 s", dock.shown)
        dock = dock.tick(15_000)
        assertFalse(dock.shown)
        assertTrue(dock.handleVisible(18_900, false))
        assertFalse(dock.handleVisible(19_100, false))

        assertFalse(dock.reveal(20_000).picked(21_000).shown)
        assertFalse(dock.reveal(30_000).tappedOutside(30_500).shown)
        assertTrue(dock.toggled(40_000).shown)
        assertFalse(dock.toggled(40_000).toggled(41_000).shown)
        assertEquals(dock, dock.touchedDock(42_000))
        assertFalse(dock.wantsDockTouch(42_000))
        assertFalse(dock.reveal(50_000).emptied(51_000).shown)
        val open = DockPresence().reveal(60_000)
        assertEquals("rotating or folding changes nothing", open, open.tick(61_000))
    }

    @Test
    fun theDockOpenedFromTheToolbarWakesAtItsOwnDeadlineNotTheHiddenHandles() {
        // The handle shows at 0 s, the toolbar's desktop control opens the Dock at 2 s, and nothing else happens.
        val opened = DockPresence().touchedScreen(0).toggled(2_000)
        assertTrue(opened.shown)
        assertEquals("the next wake is the Dock's deadline, not the handle it covers", 5_000L, opened.nextChange(2_000))
        assertTrue("still shown just before", opened.tick(4_999).shown)
        val hidden = opened.tick(5_000)
        assertFalse("hidden at 5 s", hidden.shown)
        assertEquals("then the handle's fade", 9_000L, hidden.nextChange(5_000))
        assertNull("then nothing more", hidden.nextChange(9_000))
        // A touch on the Dock moves the wake with its 3 s.
        assertEquals(7_000L, opened.touchedDock(4_000).nextChange(4_000))
    }

    @Test
    fun theDockIsOfferedWithTilesOrAShortcutThatCanAct() {
        // One display with no Spaces: an older Mac, or a host that cannot read them.
        val bare = DockModel.mirror(mirror(), canPickDisplay = true, canSwitchDesktop = true)
        assertTrue(bare.isEmpty)
        val shortcuts = listOf(
            DockShortcut("scale", ViewerGlyph.FIT, "Fit", "Fit"),
            DockShortcut("keyboard", ViewerGlyph.KEYBOARD, "Keyboard", "Show keyboard", enabled = false),
            DockShortcut("settings", ViewerGlyph.SETTINGS, "Settings", "Settings"),
        )
        assertTrue("the Mirror toolbar's actions still offer the Dock", bare.offered(shortcuts))
        assertFalse("no tiles and no shortcuts", bare.offered(emptyList()))
        assertFalse("no tiles and no shortcut that can act", bare.offered(shortcuts.map { it.copy(enabled = false) }))
        val twoDisplays = DockModel.mirror(mirror(displays = listOf(main, side)), canPickDisplay = true, canSwitchDesktop = true)
        assertTrue("tiles alone offer it (windows mode has no shortcuts)", twoDisplays.offered(emptyList()))
    }

    @Test
    fun theHandleShowsTheDockOnATapOrAnUpwardSwipe() {
        assertTrue(DockHandle.reveals(0f, 0f, 10f))
        assertTrue(DockHandle.reveals(4f, -6f, 10f))
        assertTrue(DockHandle.reveals(3f, -40f, 10f))
        assertTrue(DockHandle.reveals(20f, -30f, 10f))
        assertFalse(DockHandle.reveals(40f, -20f, 10f))
        assertFalse(DockHandle.reveals(0f, 40f, 10f))
    }

    // The Mac's Dock (kind 218): its apps first, the old tiles on the second page.
    private val dockOffer = "3c4d5e6f-7a8b-4c9d-8e0f-1a2b3c4d5e6f"
    private val appIds = listOf("4d5e6f70-8b9c-4dae-9f10-2b3c4d5e6f70", "5e6f7081-9cad-4ebf-a021-3c4d5e6f7081",
        "6f708192-adbe-4fc0-b132-4d5e6f708192")
    private val served = sill.protocol.MacDock.Catalog(dockOffer, listOf(
        sill.protocol.MacDock.App(appIds[0], "Finder", true, null),
        sill.protocol.MacDock.App(appIds[1], "Notes", false, null),
        sill.protocol.MacDock.App(appIds[2], "Terminal", true, null)), sill.protocol.MacDock.LIVE_ORDER, null)

    @Test
    fun theMacsDockAppsInItsOrderEachWithItsOwnIdAndRunningDot() {
        val apps = DockModel.apps(served, enabled = true)
        assertEquals(listOf("Finder", "Notes", "Terminal"), apps.map { it.label })
        assertEquals(appIds.map { "app:$it" }, apps.map { it.key })
        assertEquals(listOf(true, false, true), apps.map { it.running })
        assertTrue(apps.none { it.current })
        assertTrue(apps.all { it.enabled })
        assertEquals(listOf("Finder, open", "Notes", "Terminal, open"), apps.map { it.description })
        assertTrue("inert while not allowed", DockModel.apps(served, enabled = false).none { it.enabled })
        assertTrue(DockModel.apps(null, enabled = true).isEmpty())
    }

    @Test
    fun bothModesOpenOnTheAppsAndKeepTheirTilesOnTheSecondPage() {
        val apps = DockModel.apps(served, enabled = true)
        val desktopsPage = DockModel.mirror(mirror(spaces = spaces(3, current = 2)), true, true)
        assertEquals("an older Mac: as before", desktopsPage,
            DockModel.page(apps, desktopsPage, null, served = false, secondary = false, windows = false))
        assertEquals(DockItems(apps, emptyList()), DockModel.page(apps, desktopsPage, null, served = true, secondary = false, windows = false))
        assertEquals("Display turns to the desktops", desktopsPage,
            DockModel.page(apps, desktopsPage, null, served = true, secondary = true, windows = false))
        assertEquals("a second page that emptied falls back to the apps", apps,
            DockModel.page(apps, DockItems.NONE, null, served = true, secondary = true, windows = false).leading)

        val shared = list(listOf(window(9, "Groceries"), window(3, "Notes")), Source.Window(3))
        val windowTiles = DockModel.windows(shared, canSwitch = true, canPick = true)
        val picker = DockModel.otherApps(canPick = true)
        assertEquals(DockItems(apps, listOf(picker)), DockModel.page(apps, windowTiles, picker, served = true, secondary = false, windows = true))
        val second = DockModel.page(apps, windowTiles, picker, served = true, secondary = true, windows = true)
        assertEquals("Windows: the shared app's windows, each still separate", windowTiles.leading, second.leading)
        assertTrue(second.trailing.isEmpty())
        assertTrue(DockModel.hasSecondPage(windowTiles, windows = true))
        val lone = DockModel.windows(list(listOf(window(3, "Notes")), Source.Window(3)), true, true)
        assertFalse("one window: no second page", DockModel.hasSecondPage(lone, windows = true))
        assertEquals("Other Apps before any window is shared", listOf(picker),
            DockModel.page(apps, DockItems.NONE, picker, served = true, secondary = false, windows = true).trailing)
    }

    @Test
    fun thePageButtonTurnsOnlyAShownDockAndEveryRevealStartsOnTheApps() {
        var presence = DockPresence().flipPage(0)
        assertFalse(presence.secondary)
        presence = presence.reveal(0)
        assertFalse(presence.secondary)
        presence = presence.flipPage(2_000)
        assertTrue(presence.secondary && presence.shown)
        assertTrue("turning the page is a touch", presence.tick(4_900).shown)
        presence = presence.flipPage(4_900).flipPage(5_000).tick(8_000)
        assertFalse(presence.shown || presence.secondary)
        assertFalse(presence.reveal(9_000).secondary)
    }
}
