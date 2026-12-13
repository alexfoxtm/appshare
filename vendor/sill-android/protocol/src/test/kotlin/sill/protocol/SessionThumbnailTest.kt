package sill.protocol

import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class SessionThumbnailTest {
    private val scope = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
    private val other = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
    private val jpeg = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte(), 0xD9.toByte())

    @Test fun helloAsksOnAPairedSessionWithoutACatalogFlag() {
        val paired = Payloads.hello("0.6.2", "10", "Galaxy Fold", sessionThumbnails = true)
        val plain = Payloads.hello("0.6.2", "10", "Galaxy Fold", sessionThumbnails = false)
        assertEquals(SessionThumbnails.GENERATION, paired[SessionThumbnails.KEY])
        assertFalse(plain.containsKey(SessionThumbnails.KEY))
        assertFalse(paired.containsKey("catalog"))
        assertFalse(paired.containsKey("allApps"))
        assertFalse(paired.containsKey("windowPicker"))
    }

    @Test fun payloadIsTheScopeWindowAndJpegWithin64KiB() {
        val shot = SessionThumbnails.parse(SessionThumbnails.encode(scope, 0x01020304L, jpeg))
        assertEquals(scope, shot?.scope)
        assertEquals(0x01020304L, shot?.windowID)
        assertContentEquals(jpeg, shot?.jpeg)

        val upper = scope.replace('a', 'A')
        assertNull(SessionThumbnails.parse(SessionThumbnails.encode(upper, 8, jpeg)))
        assertNull(SessionThumbnails.parse(SessionThumbnails.encode(scope, 8, byteArrayOf(0x00, 0x01, 0x02, 0x03))))
        assertNull(SessionThumbnails.parse(ByteArray(SessionThumbnails.MAX_BYTES + 1)))
        assertNull(SessionThumbnails.parse(ByteArray(SessionThumbnails.SCOPE_BYTES + 4)))

        val full = ByteArray(SessionThumbnails.MAX_BYTES)
        SessionThumbnails.encode(scope, 8, jpeg).copyInto(full)
        full[SessionThumbnails.SCOPE_BYTES + 4] = 0xFF.toByte()
        full[SessionThumbnails.SCOPE_BYTES + 5] = 0xD8.toByte()
        assertEquals(8L, SessionThumbnails.parse(full)?.windowID)

        val dirty = SessionThumbnails.encode(scope, 8, jpeg)
        dirty[0] = 0x00
        assertNull(SessionThumbnails.parse(dirty))
    }

    @Test fun admitsOnlyTheCurrentPairedUnlockedForegroundList() {
        val list = windows()
        val shot = SessionThumbnails.Shot(scope, 8, jpeg)
        assertTrue(SessionThumbnails.admits(shot, list, paired = true, foreground = true))
        assertFalse(SessionThumbnails.admits(shot, list, paired = false, foreground = true))
        assertFalse(SessionThumbnails.admits(shot, list, paired = true, foreground = false))
        assertFalse(SessionThumbnails.admits(shot, list.copy(locked = true), paired = true, foreground = true))
        assertFalse(SessionThumbnails.admits(shot, list.copy(scopedWindowSwitch = other), paired = true, foreground = true))
        assertFalse(SessionThumbnails.admits(shot.copy(windowID = 99), list, paired = true, foreground = true))
        assertFalse(SessionThumbnails.admits(shot, list.copy(scopedWindow = false, active = Source.Desktop), paired = true, foreground = true))
        assertFalse(SessionThumbnails.admits(shot, list.copy(active = Source.None), paired = true, foreground = true))
    }

    @Test fun hidingSiblingPreviewsDropsTheirImagesButKeepsTheCurrentWindow() {
        val list = windows().copy(active = Source.Window(7), siblingWindowPreviews = true)
        val reel = SessionThumbnails.Reel()
        val active = SessionThumbnails.Shot(scope, 7, jpeg)
        val sibling = SessionThumbnails.Shot(scope, 8, jpeg)
        assertTrue(reel.offer(active, list, paired = true, foreground = true))
        assertTrue(reel.offer(sibling, list, paired = true, foreground = true))
        assertEquals(setOf(7L, 8L), reel.sync(list, paired = true, foreground = true).keys)

        val hidden = list.copy(siblingWindowPreviews = false)
        assertEquals(setOf(7L), reel.sync(hidden, paired = true, foreground = true).keys)
        assertFalse(reel.offer(sibling, hidden, paired = true, foreground = true))
        assertTrue(reel.offer(active, hidden, paired = true, foreground = true))
    }

    @Test fun replacingTheStreamDropsQueuedCaptionsAndImages() {
        val reel = SessionThumbnails.Reel()
        val list = windows()
        assertTrue(reel.offer(SessionThumbnails.Shot(scope, 8, jpeg), list, paired = true, foreground = true))
        assertEquals(listOf("Mail"), reel.pendingCaptions())
        reel.replace()
        assertTrue(reel.pendingCaptions().isEmpty())
        assertTrue(reel.sync(list, paired = true, foreground = true).isEmpty())

        assertTrue(reel.offer(SessionThumbnails.Shot(scope, 8, jpeg), list, paired = true, foreground = true))
        assertContentEquals(jpeg, reel.sync(list, paired = true, foreground = true)[8])
        assertTrue(reel.pendingCaptions().isEmpty())
        assertTrue(reel.offer(SessionThumbnails.Shot(scope, 7, jpeg), list, paired = true, foreground = true))
        assertEquals(listOf("Notes"), reel.pendingCaptions())
        assertTrue(reel.sync(list.copy(scopedWindowSwitch = other), paired = true, foreground = true).isEmpty())
        assertTrue(reel.pendingCaptions().isEmpty())
    }

    @Test fun aTightBudgetKeepsThePlaceholderForAnEvictedPreview() {
        val list = windows()
        val reel = SessionThumbnails.Reel(budget = jpeg.size)
        assertTrue(reel.offer(SessionThumbnails.Shot(scope, 7, jpeg), list, paired = true, foreground = true))
        assertTrue(reel.offer(SessionThumbnails.Shot(scope, 8, jpeg), list, paired = true, foreground = true))
        val shown = reel.sync(list, paired = true, foreground = true)
        assertNull(shown[7])
        assertContentEquals(jpeg, shown[8])
        assertEquals(listOf(7L, 8L), WindowPicker.scopedTabs(list).map { it.id })
        assertTrue(reel.sync(list, paired = true, foreground = false).isEmpty())
    }

    @Test fun desktopFlipStaysInsideWholeHost() {
        val list = windows()
        assertNull(SessionThumbnails.hostFlip(list, rememberedWindow = 7, localPaired = true))
        val desktop = list.copy(scopedWindow = false, scopedWindowSwitch = null, active = Source.Desktop)
        assertNull(SessionThumbnails.hostFlip(desktop, rememberedWindow = 7, localPaired = false))
        assertEquals(Source.Window(7), SessionThumbnails.hostFlip(desktop, rememberedWindow = 7, localPaired = true)?.source)
        assertEquals("Notes", SessionThumbnails.hostFlip(desktop, rememberedWindow = 7, localPaired = true)?.caption)
        assertEquals(Source.Window(7), SessionThumbnails.hostFlip(desktop, rememberedWindow = null, localPaired = true)?.source)
        assertEquals("Mail", SessionThumbnails.hostFlip(desktop, rememberedWindow = 8, localPaired = true)?.caption)
        val window = desktop.copy(active = Source.Window(8))
        assertEquals(Source.Desktop, SessionThumbnails.hostFlip(window, rememberedWindow = 8, localPaired = true)?.source)
        assertEquals("Desktop", SessionThumbnails.hostFlip(window, rememberedWindow = 8, localPaired = true)?.caption)
        assertNull(SessionThumbnails.hostFlip(window.copy(locked = true), rememberedWindow = 8, localPaired = true))
        assertNull(SessionThumbnails.hostFlip(desktop.copy(windows = emptyList()), rememberedWindow = null, localPaired = true))
        assertEquals(Source.Desktop, SessionThumbnails.hostFlip(
            list.copy(scopedWindow = false, active = Source.Window(8)), rememberedWindow = 8, localPaired = true)?.source)
    }

    @Test fun headerFitsTilesThenChooseAppAndDoesNotMixInDesktop() {
        assertEquals(SessionThumbnails.Fit(true, true, false),
            SessionThumbnails.fit(300, 100, 80, wantTiles = true, wantChoose = true, wantFlip = true))
        assertEquals(SessionThumbnails.Fit(true, false, false),
            SessionThumbnails.fit(150, 100, 80, wantTiles = true, wantChoose = true, wantFlip = false))
        assertEquals(SessionThumbnails.Fit(false, true, false),
            SessionThumbnails.fit(90, 100, 80, wantTiles = true, wantChoose = true, wantFlip = false))
        assertEquals(SessionThumbnails.Fit(false, true, true),
            SessionThumbnails.fit(200, 100, 80, wantTiles = false, wantChoose = true, wantFlip = true))
        assertEquals(SessionThumbnails.Fit(false, false, false),
            SessionThumbnails.fit(50, 100, 80, wantTiles = false, wantChoose = true, wantFlip = true))
    }

    @Test fun sessionDeliversTheShotOnlyWhileThatScopeIsForeground() {
        val shots = mutableListOf<SessionThumbnails.Shot>()
        val session = Session(Target("127.0.0.1", 1, ByteArray(32)), DeviceIdentity.generate(),
            "Galaxy Fold", "0.1", "1", object : SessionListener {
                override fun onSessionThumbnail(shot: SessionThumbnails.Shot) { shots.add(shot) }
            })
        val open = Session(Target("127.0.0.1", 1, null), DeviceIdentity.generate(),
            "Galaxy Fold", "0.1", "1", object : SessionListener {
                override fun onSessionThumbnail(shot: SessionThumbnails.Shot) { shots.add(shot) }
            })
        try {
            val list = windows()
            val field = Session::class.java.getDeclaredField("windowList").apply { isAccessible = true }
            val handle = Session::class.java.getDeclaredMethod("handle", Message::class.java).apply { isAccessible = true }
            val payload = SessionThumbnails.encode(scope, 8, jpeg)
            val message = Message(Kind.SESSION_THUMBNAIL, 0.0, false, payload)
            field.set(session, list)
            handle.invoke(session, message)
            assertEquals(8L, shots.single().windowID)
            shots.clear()

            session.setBackgroundPaused(true)
            handle.invoke(session, message)
            assertTrue(shots.isEmpty())
            session.setBackgroundPaused(false)

            field.set(session, list.copy(locked = true))
            handle.invoke(session, message)
            field.set(session, list.copy(scopedWindowSwitch = other))
            handle.invoke(session, message)
            field.set(open, list)
            handle.invoke(open, message)
            assertTrue(shots.isEmpty())
        } finally {
            session.close()
            open.close()
        }
    }

    private fun windows(): WindowList {
        val payload = """{"windows":[{"id":7,"title":"Notes"},{"id":8,"title":"Mail"}],
            "active":{"window":{"_0":7}},"scopedWindow":true,"scopedWindowSwitch":"$scope","launchID":"launch-1"}"""
        return WindowList.parse(payload.toByteArray())!!
    }
}
