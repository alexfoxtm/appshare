package sill.protocol

import java.util.LinkedHashSet
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class MirrorWorkspacePreviewTest {
    private val display = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
    private val jpeg = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte(), 0xD9.toByte())

    @Test fun pictureRoundTripsAndRefusesAPicturePastTheCap() {
        val encoded = requireNotNull(MirrorWorkspacePreviews.encode(display, "42", jpeg))
        assertTrue(encoded.size <= MirrorWorkspacePreviews.MAX_BYTES)
        assertEquals(MirrorWorkspacePreviews.Shot(display, "42", jpeg), MirrorWorkspacePreviews.parse(encoded))
        val largest = "18446744073709551615"
        val wide = requireNotNull(MirrorWorkspacePreviews.encode(display, largest, jpeg))
        assertEquals(largest, MirrorWorkspacePreviews.parse(wide)?.space)
        assertNull(MirrorWorkspacePreviews.encode(display, "0", jpeg))
        assertNull(MirrorWorkspacePreviews.encode(display.uppercase(), "42", jpeg))
        assertNull(MirrorWorkspacePreviews.encode(display, "42", byteArrayOf(0xFF.toByte(), 0xD8.toByte())))
        assertNull(MirrorWorkspacePreviews.encode(display, "42", ByteArray(MirrorWorkspacePreviews.MAX_BYTES)))
        val tooLarge = encoded + ByteArray(MirrorWorkspacePreviews.MAX_BYTES)
        assertNull(MirrorWorkspacePreviews.parse(tooLarge))
    }

    @Test fun helloCarriesTheFlagOnlyWhenTheViewerAsks() {
        val asked = Payloads.hello("1", "1", "Galaxy", viewerModes = true, mirrorWorkspacePreviews = true)
        assertEquals(1, asked["mirrorWorkspacePreviews"])
        assertEquals(1, asked["mirrorWorkspaces"])
        assertFalse(Payloads.hello("1", "1", "Galaxy", viewerModes = true).containsKey("mirrorWorkspacePreviews"))
        assertFalse(Payloads.hello("1", "1", "Galaxy", mirrorWorkspacePreviews = true).containsKey("mirrorWorkspacePreviews"))
        assertFalse(Payloads.hello("1", "1", "Galaxy").containsKey("mirrorWorkspacePreviews"))
    }

    @Test fun localSnapshotWinsOverTheHostPicture() {
        assertEquals(MirrorWorkspacePreviews.CardPicture.LOCAL, MirrorWorkspacePreviews.choose(hasLocal = true, hasHost = true))
        assertEquals(MirrorWorkspacePreviews.CardPicture.LOCAL, MirrorWorkspacePreviews.choose(hasLocal = true, hasHost = false))
        assertEquals(MirrorWorkspacePreviews.CardPicture.HOST, MirrorWorkspacePreviews.choose(hasLocal = false, hasHost = true))
        assertEquals(MirrorWorkspacePreviews.CardPicture.NONE, MirrorWorkspacePreviews.choose(hasLocal = false, hasHost = false))
    }

    @Test fun thirtyThreeListedCardsKeepTheCatalogLimit() {
        val listed = (1..33).map { "display-a" to it.toString() }
        val kept = MirrorWorkspacePreviews.hostPicturesToKeep(listed, "display-a")
        assertEquals(32, MirrorWorkspacePreviews.HOST_PICTURE_LIMIT)
        assertEquals(32, kept.size)
        assertEquals("display-a" to "1", kept.first())
        assertEquals("display-a" to "32", kept.last())
        assertFalse(kept.contains("display-a" to "33"))
        assertEquals(listed.take(32), MirrorWorkspacePreviews.hostPicturesToKeep(listed.take(32), "display-a"))
        val after = MirrorWorkspacePreviews.hostPicturesToKeep(
            listed.filter { it.second != "2" }, "display-a")
        assertFalse(after.contains("display-a" to "2"))
        assertTrue(after.contains("display-a" to "3"))
        assertTrue(after.contains("display-a" to "1"))
        assertTrue(after.contains("display-a" to "33"))
        assertEquals(
            MirrorWorkspacePreviews.CardPicture.LOCAL,
            MirrorWorkspacePreviews.choose(hasLocal = true, hasHost = true),
        )
    }

    @Test fun grantedDisplayKeepsBothPicturesWhenAnotherDisplayHasThirtyTwo() {
        val listed = (1..32).map { "display-a" to it.toString() } + listOf("display-b" to "33", "display-b" to "34")
        val kept = MirrorWorkspacePreviews.hostPicturesToKeep(listed, "display-b")
        assertEquals(listOf("display-b" to "33", "display-b" to "34"), kept)
        assertEquals(32, MirrorWorkspacePreviews.hostPicturesToKeep(listed, "display-a").size)
    }

    @Test fun visitingSeventeenSpacesStillLeavesSpaceOneAPicture() {
        val listed = (1..18).map { "A" to it.toString() }
        val host = listed.take(17).toMutableSet()
        val local = LinkedHashSet<Pair<String, String>>()
        local.add("A" to "18")
        for (i in 1..17) {
            local.add("A" to i.toString())
            while (local.size > 16) local.remove(local.first())
            host.retainAll(MirrorWorkspacePreviews.hostPicturesToKeep(listed, "A").toSet())
        }
        val first = "A" to "1"
        assertFalse(local.contains(first))
        assertEquals(
            MirrorWorkspacePreviews.CardPicture.HOST,
            MirrorWorkspacePreviews.choose(local.contains(first), host.contains(first)),
        )
    }

    @Test fun returnAskIsNotAPicture() {
        assertTrue(MirrorWorkspacePreviews.isReturnAsk(MirrorWorkspacePreviews.RETURN_ASK))
        assertNull(MirrorWorkspacePreviews.parse(MirrorWorkspacePreviews.RETURN_ASK))
    }
}
