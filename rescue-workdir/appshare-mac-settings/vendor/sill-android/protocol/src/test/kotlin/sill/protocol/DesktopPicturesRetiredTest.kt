package sill.protocol

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/**
 * The desktop pictures are gone (2026-12, the Dock replaced them): a paired Galaxy's hello no longer asks a Mac for
 * them, and a picture an older Mac still sends (kind 217) reaches no picture listener, only the catch-all for kinds
 * this build does not know.
 */
class DesktopPicturesRetiredTest {
    private fun session(listener: SessionListener = object : SessionListener {}) =
        Session(Target("fixture.local", 1, ByteArray(32)), DeviceIdentity.generate(), "Fixture", "1", "1", listener)

    @Test fun aPairedHelloAsksForTheDesktopsButNoPictures() {
        val session = session()
        try {
            Session::class.java.getDeclaredField("supportsViewerModes").apply { isAccessible = true }.setBoolean(session, true)
            val hello = session.helloPayload()
            assertEquals(1, hello["viewerModes"])
            assertEquals(1, hello["mirrorWorkspaces"])
            assertFalse("mirrorWorkspacePreviews" in hello, "$hello")
        } finally {
            session.close()
        }
    }

    @Test fun anOlderMacsDesktopPictureReachesNoPictureListener() {
        val heard = mutableListOf<String>()
        val others = mutableListOf<Int>()
        val session = session(object : SessionListener {
            override fun onThumbnail(windowID: Long, jpeg: ByteArray) { heard.add("thumbnail") }
            override fun onSessionThumbnail(shot: SessionThumbnails.Shot) { heard.add("session thumbnail") }
            override fun onPickerPreview(shot: PickerPreviews.Shot) { heard.add("picker preview") }
            override fun onAppIcon(bundleID: String, png: ByteArray) { heard.add("app icon") }
            override fun onOther(kind: Int, payload: ByteArray) { others.add(kind) }
        })
        try {
            // The picture as an older Mac framed it: a lowercase display UUID, the Space id (8 bytes, big-endian), a JPEG.
            val display = "cccccccc-cccc-4ccc-8ccc-cccccccccccc".toByteArray()
            val space = byteArrayOf(0, 0, 0, 0, 0, 0, 0, 42)
            val jpeg = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte(), 0xD9.toByte())
            val handle = Session::class.java.getDeclaredMethod("handle", Message::class.java).apply { isAccessible = true }
            handle.invoke(session, Message(217, Wire.now(), false, display + space + jpeg))
            assertTrue(heard.isEmpty(), "$heard")
            assertEquals(listOf(217), others)
        } finally {
            session.close()
        }
    }
}
