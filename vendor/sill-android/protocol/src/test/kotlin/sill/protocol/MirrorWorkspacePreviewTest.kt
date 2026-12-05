package sill.protocol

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
}
