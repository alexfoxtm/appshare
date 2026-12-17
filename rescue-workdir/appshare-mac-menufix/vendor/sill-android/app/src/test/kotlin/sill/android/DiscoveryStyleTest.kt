package sill.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.AccountSnapshot
import sill.protocol.DesignTokens
import sill.protocol.FoldPose
import sill.protocol.HingeBand
import sill.protocol.Surfaces

/** Cover, expanded, book and tabletop placement for the Your Macs column. */
class DiscoveryStyleTest {
    @Test fun appearanceSwitchChangesTheChooserSecondaryAction() {
        val appearances = listOf(DesignTokens.Appearance.DARK, DesignTokens.Appearance.LIGHT, DesignTokens.Appearance.CUSTOM)
        val looks = appearances.map {
            ButtonLook.of(ButtonHierarchy.SECONDARY, pressed = false, enabled = true,
                palette = it.palette(systemIsDark = true))
        }

        assertEquals(listOf(DesignTokens.Bg.CONTROL, DesignTokens.Gray.S200, DesignTokens.Brand.S800), looks.map { it.fill })
        assertEquals(listOf(DesignTokens.Border.PRIMARY, DesignTokens.Gray.S400, DesignTokens.Brand.S700), looks.map { it.border })
    }

    @Test fun coverAndFlatExpandedUseTheWholeWindow() {
        val cover = DiscoveryStyle.arrange(1080, 2400, 2.75f, null)
        assertEquals(FoldPose.FULL, cover.pose)
        assertEquals(-1, cover.footerTop)
        assertEquals(0, cover.pageLeft)
        assertEquals(0, cover.pageTop)
        assertEquals(1080, cover.pageWidth)
        assertEquals(2400, cover.pageHeight)
        assertEquals((cover.pageWidth - cover.columnWidth) / 2, cover.columnX)
        assertTrue(cover.columnRight <= cover.pageLeft + cover.pageWidth)

        val expanded = DiscoveryStyle.arrange(
            2200, 1840, 2.5f,
            HingeBand(0, 900, 2200, 940, vertical = false, halfOpen = false, occludes = false),
        )
        assertEquals(FoldPose.FULL, expanded.pose)
        assertEquals(-1, expanded.footerTop)
        assertEquals(2200, expanded.pageWidth)
        assertEquals(1840, expanded.pageHeight)
    }

    @Test fun tabletopPutsManualActionsBelowTheHinge() {
        val hinge = HingeBand(0, 900, 800, 940, vertical = false, halfOpen = true)
        val place = DiscoveryStyle.arrange(800, 1800, 2f, hinge)
        assertEquals(FoldPose.TABLETOP, place.pose)
        assertEquals(0, place.pageTop)
        assertEquals(900, place.pageHeight)
        assertEquals(940, place.footerTop)
        assertTrue(place.pageTop + place.pageHeight <= hinge.top)
        assertTrue(place.footerTop >= hinge.bottom)
        assertTrue(place.columnRight <= place.pageWidth)
    }

    @Test fun bookKeepsTheColumnOnTheWiderPageOffTheHinge() {
        val hinge = HingeBand(700, 0, 780, 900, vertical = true, halfOpen = true)
        val place = DiscoveryStyle.arrange(1800, 900, 2f, hinge)
        assertEquals(FoldPose.BOOK, place.pose)
        assertEquals(-1, place.footerTop)
        assertEquals(780, place.pageLeft)
        assertEquals(1020, place.pageWidth)
        assertTrue(place.columnLeft >= hinge.right)
        assertTrue(place.columnRight <= place.pageLeft + place.pageWidth)
        assertTrue(place.pageLeft >= hinge.right)
    }

    @Test fun wideColumnStaysWithinTheSharedMaximum() {
        val place = DiscoveryStyle.arrange(4000, 2000, 1f, null)
        assertTrue(place.columnWidth <= DiscoveryStyle.COLUMN_MAX_DP)
        assertEquals((4000 - place.columnWidth) / 2, place.columnX)
    }

    @Test fun columnMatchesIpadWidths() {
        val regular = DiscoveryStyle.column(820, 1f)
        assertEquals(680, regular.first)
        assertEquals(70, regular.second)
        val compact = DiscoveryStyle.column(375, 1f)
        assertEquals(339, compact.first)
        assertEquals(18, compact.second)
    }

    @Test fun permissionSetupFollowsAddMacAndPrecedesTheFooter() {
        val empty = ChooserFixture.signedOutEmpty()
        val setup = empty.copy(caps = empty.caps + "permissionSetup", onPermissions = {})
        val spoken = ChooserContract.spoken(setup)
        assertEquals(
            listOf("Add a Mac…", "Set up app permissions", "Requires AppShare on your Mac."),
            spoken.takeLast(4).dropLast(1),
        )
    }

    @Test fun nearbySearchStateFollowsTheChooserContract() {
        val empty = ChooserFixture.signedOutEmpty()
        val searching = empty.copy(nearbySearch = DiscoveryLoop.NearbySearch.SEARCHING)
        assertEquals(Surfaces.Role.TEXT, searching.slots.single { it.id == "alsoLooking" }.role)
        assertTrue("Also looking nearby" in ChooserContract.spoken(searching))
        assertFalse("Search Nearby" in ChooserContract.spoken(searching))

        val stopped = searching.copy(nearbySearch = DiscoveryLoop.NearbySearch.STOPPED)
        assertTrue("Search Nearby" in ChooserContract.spoken(stopped))
        assertFalse("Also looking nearby" in ChooserContract.spoken(stopped))
    }

    @Test fun emptySignedOutFollowsTheChooserContract() {
        val spoken = ChooserContract.spoken(ChooserFixture.signedOutEmpty())
        assertEquals(
            listOf(
                "Your Macs",
                "Looking for Macs on this network",
                "AppShare Network",
                "Signed out",
                "Sign In",
                "Search Nearby",
                "Add a Mac…",
                "Requires AppShare on your Mac.",
                "AppShare version ${BuildConfig.VERSION_NAME}, build ${BuildConfig.VERSION_CODE}",
            ),
            spoken,
        )
        for (action in DiscoveryStyle.Copy.ADD_MAC_ACTIONS) assertFalse(spoken.contains(action))
        assertFalse(spoken.contains(DiscoveryStyle.Copy.LOOK))
        assertFalse(spoken.contains(DiscoveryStyle.Copy.MANAGE))
        assertTrue(spoken.contains(DiscoveryStyle.Copy.SEARCH_NEARBY))
        assertEquals(
            "On your Mac, choose Pair Device\u2026 in the AppShare menu, then scan the code.",
            DiscoveryStyle.Copy.SCAN_PROMPT,
        )
        assertEquals(
            listOf("Scan the code", "Enter Code Instead", "Scan Code Instead"),
            DiscoveryStyle.Copy.ADD_MAC_ACTIONS,
        )
    }

    @Test fun pairedListKeepsTheMacBeforeTheNetworkAndTheToggleFlips() {
        val list = ChooserFixture.onePairedSignedOut()
        val spoken = ChooserContract.spoken(list)
        assertEquals("Show as tiles", spoken[1])
        assertEquals("Parity Mac A, Paired", spoken[2])
        assertTrue(spoken.indexOf("Parity Mac A, Paired") < spoken.indexOf("AppShare Network"))
        val tiles = list.copy(tiles = true)
        val flipped = ChooserContract.spoken(tiles)
        assertEquals("Show as list", flipped[1])
        assertEquals("Parity Mac A, Paired", flipped[2])
        assertEquals(list.macs, tiles.macs)
    }

    @Test fun authorizingDoesNotAlsoOfferSignIn() {
        val face = ChooserContract.networkFace(
            AccountSnapshot("needsLogin", null, null, null, emptyList(), null, false),
            authorizing = true,
            loginCancelled = false,
        )
        assertEquals(setOf("networkAuthorizing"), face.caps)
        assertEquals("Finish signing in in your browser.", face.status)
    }

    @Test fun paletteIsOpaqueBlackGraphiteAndWhite() {
        val palette = DiscoveryStyle.palette
        assertEquals(DesignTokens.Neutral.CANVAS, palette.canvas)
        assertEquals(0xFF000000.toInt(), palette.canvas)
        assertTrue(palette.channels.all { DiscoveryStyle.rgbEqual(it) })
        assertTrue(DiscoveryStyle.contrast(palette.ink, palette.canvas) >= 7.0)
        assertTrue(DiscoveryStyle.contrast(palette.actionInk, palette.accent) >= 7.0)
    }
}
