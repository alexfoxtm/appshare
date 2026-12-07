package sill.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.MacDock
import sill.protocol.WindowList
import java.util.Base64

/**
 * The phone's side of the Mac's Dock (MacDockState.kt): when to ask, the catalog and its icons decoded once each,
 * a new viewer mode dropping the old catalog, and one open at a time matched to its answer.
 */
class MacDockStateTest {
    private val offer = "1a2b3c4d-5e6f-4a7b-8c9d-0e1f2a3b4c5d"
    private val appA = "2b3c4d5e-6f70-4b8c-9dae-1f2a3b4c5d6e"
    private val appB = "3c4d5e6f-7081-4c9d-aebf-2a3b4c5d6e7f"
    private val icon = Base64.getEncoder().encodeToString(byteArrayOf(-119, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73,
        72, 68, 82, 0, 0, 0, 56, 0, 0, 0, 56, 8, 6, 0, 0, 0))
    private var decoded = 0
    private val state = MacDockState { png -> decoded++; "icon:${png.size}" }

    private fun list(mode: String = "mirror", generation: String = "00000000-0000-4000-8000-000000000001",
                     dock: Boolean = true, locked: Boolean = false) = WindowList.parse(
        ("""{"macName":"Fixture","windows":[],"active":{"desktop":{}},"scopedWindow":true""" +
            (if (dock) ""","macDock":1""" else "") + (if (locked) ""","locked":true""" else "") +
            ""","viewerModes":{"generation":"$generation","offered":["mirror","windows"],"active":"$mode"}}""").toByteArray())!!

    private fun catalog(id: String = offer) = MacDock.Catalog(id, listOf(
        MacDock.App(appA, "Notes", true, icon), MacDock.App(appB, "Calendar", false, null)), MacDock.LIVE_ORDER, null)

    @Test fun aMacThatServesItsDockIsAskedOnceThenSpaced() {
        assertFalse("an older Mac is never asked", state.observe(list(dock = false)))
        assertFalse(state.request(0, force = true))
        assertTrue("a Mac that serves it is asked at once", state.observe(list()))
        assertTrue(state.request(0, force = true))
        assertFalse("the same list asks nothing more", state.observe(list()))
        assertFalse("each opening of the Dock is spaced 2 s", state.request(1_000, force = false))
        assertTrue(state.request(2_000, force = false))
        state.requestUnsent()
        assertTrue("an unsent request does not hold off the next", state.request(2_100, force = false))
    }

    @Test fun iconsAreDecodedOncePerImageAndANewCatalogRedrawsInPlace() {
        state.observe(list())
        state.received(catalog())
        assertEquals(listOf("Notes", "Calendar"), state.catalog?.apps?.map { it.name })
        assertEquals(mapOf(appA to "icon:29"), state.icons)
        state.received(catalog("4d5e6f70-8b9c-4dae-9f10-2b3c4d5e6f70"))
        assertEquals("the same image is not decoded again", 1, decoded)
        assertEquals(mapOf(appA to "icon:29"), state.icons)
    }

    @Test fun aNewViewerModeDropsTheCatalogAndAsksAgain() {
        state.observe(list())
        state.received(catalog())
        assertNotNull(state.open(offer, appA, windows = false, now = 0))
        assertTrue("windows picked: ask again", state.observe(list(mode = "windows", generation = "00000000-0000-4000-8000-000000000002")))
        assertNull("the old catalog is gone", state.catalog)
        assertNull("so is the open that waited under it", state.opening)
        assertFalse("a lock stops it", state.observe(list(locked = true)))
        assertNull(state.catalog)
        assertTrue("unlocked: asked again", state.observe(list()))
    }

    @Test fun oneOpenAtATimeMatchedToItsAnswer() {
        state.observe(list())
        state.received(catalog())
        assertNull("an id of no catalog", state.open(offer, "5e6f7081-9cad-4ebf-a021-3c4d5e6f7081", windows = true, now = 0))
        assertNull("another catalog's id", state.open("6f708192-adbe-4fc0-b132-4d5e6f708192", appA, windows = true, now = 0))
        val opening = state.open(offer, appB, windows = true, now = 0)
        assertEquals("Calendar", opening?.name)
        assertNull("one open at a time", state.open(offer, appA, windows = true, now = 100))
        assertNull("an answer to another open is nothing", state.result(MacDock.Result(offer, appA, true, null)))
        assertEquals(opening, state.result(MacDock.Result(offer, appB, false, "Calendar has no window AppShare can share.")))
        assertNull(state.opening)
        assertNotNull(state.open(offer, appA, windows = true, now = 200))
        assertNotNull("an open that never got its answer gives way after 12 s",
            state.open(offer, appB, windows = true, now = 200 + MacDockState.OPEN_WAIT_MS))
    }

    @Test fun aChooseResultReturnsTheOpeningWithoutANoteAndAnOpenCopyMatchesTheCopy() {
        state.observe(list())
        state.received(catalog())
        val opening = state.open(offer, appA, windows = true, now = 0)
        val copyOffer = "7a8b9c0d-1e2f-4a3b-8c4d-5e6f708192a3"
        val copyA = "8b9c0d1e-2f30-4b4c-9d5e-6f708192a3b4"
        val copyB = "9c0d1e2f-3041-4c5d-ae6f-708192a3b4c5"
        val choose = MacDock.Copies(copyOffer, listOf(
            MacDock.Copy(copyA, "Claude", "Chat", 1_700_000_000),
            MacDock.Copy(copyB, "Claude (2)", "Hidden", 1_700_000_100),
        ))
        val answer = MacDock.Result(offer, appA, false, null, choose)
        assertNull(answer.note)
        assertEquals(opening, state.result(answer))
        assertNull(state.opening)
        assertNull("a blank name is no open", state.openCopy(copyOffer, copyA, "  ", windows = true, now = 100))
        val picked = state.openCopy(copyOffer, copyA, "Claude", windows = true, now = 100)
        assertEquals(copyOffer, picked?.offer)
        assertEquals(copyA, picked?.id)
        assertEquals("Claude", picked?.name)
        assertTrue(picked?.windows == true)
        assertNull("one open at a time", state.openCopy(copyOffer, copyB, "Claude", windows = true, now = 200))
        assertEquals(picked, state.result(MacDock.Result(copyOffer, copyA, true, null)))
        assertNull(state.opening)
    }
}
