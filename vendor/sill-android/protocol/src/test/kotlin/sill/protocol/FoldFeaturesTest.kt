package sill.protocol

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNull
import kotlin.test.assertTrue

class FoldFeaturesTest {
    @Test fun rawCtrlReachesATerminal() {
        val raw = Shortcuts.flags(shift = false, alt = false, ctrl = true, meta = false, macShortcuts = false)
        assertEquals(Modifiers.CONTROL, raw)
        assertEquals(0L, raw and Modifiers.COMMAND)
        assertEquals(Shortcuts.HID_C, Shortcuts.letter('C'))
        assertEquals(Shortcuts.HID_D, Shortcuts.letter('d'))
        assertEquals(Shortcuts.letter('a'), 0x04)
        assertEquals(Shortcuts.HID_CTRL_LEFT, Shortcuts.physicalModifier(Shortcuts.HID_CTRL_LEFT, macShortcuts = false))
        @Suppress("UNCHECKED_CAST")
        val key = Input.key(Shortcuts.HID_C, true, raw)["key"] as Map<String, Any?>
        assertEquals(Shortcuts.HID_C, key["hidUsage"])
        assertEquals(true, key["down"])
        assertEquals(Modifiers.CONTROL, key["modifiers"])
        assertEquals(0L, (key["modifiers"] as Long) and Modifiers.COMMAND)
    }

    @Test fun macShortcutOptionSwapsCtrlToCommand() {
        val mac = Shortcuts.flags(shift = false, alt = false, ctrl = true, meta = false, macShortcuts = true)
        assertEquals(Modifiers.COMMAND, mac)
        assertEquals(0L, mac and Modifiers.CONTROL)
        assertEquals(Shortcuts.HID_COMMAND_LEFT, Shortcuts.physicalModifier(Shortcuts.HID_CTRL_LEFT, macShortcuts = true))
        @Suppress("UNCHECKED_CAST")
        val key = Input.key(Shortcuts.HID_C, true, mac)["key"] as Map<String, Any?>
        assertEquals(Shortcuts.HID_C, key["hidUsage"])
        assertEquals(Modifiers.COMMAND, key["modifiers"])
        val both = Shortcuts.flags(shift = true, alt = true, ctrl = true, meta = true, macShortcuts = false)
        assertEquals(Modifiers.SHIFT or Modifiers.OPTION or Modifiers.CONTROL or Modifiers.COMMAND, both)
    }

    @Test fun embeddedNewlinesNeverBecomeReturn() {
        val broken = Composer.assess("hello\nworld")
        assertIs<Composer.Assessment.Rejected>(broken)
        assertEquals(Composer.HAS_CONTROLS, broken.reason)
        assertIs<Composer.Assessment.Rejected>(Composer.assess("hello\r\nworld"))
        assertNull(Composer.typeEvent("echo hi\nthere"))
        val kept = Composer.assess("café 你好 🙂")
        assertIs<Composer.Assessment.Ok>(kept)
        assertEquals("café 你好 🙂", kept.text)
        val spaces = Composer.assess("hi  ")
        assertIs<Composer.Assessment.Ok>(spaces)
        assertEquals("hi  ", spaces.text)
        val typed = Composer.typeEvent("café 你好 🙂")!!
        @Suppress("UNCHECKED_CAST")
        val text = (typed["text"] as Map<String, Any?>)["_0"] as String
        assertEquals("café 你好 🙂", text)
        assertFalse(Composer.enterEvents().any { it.containsKey("text") })
    }

    @Test fun sendKeepsTheDraftWhenRejectedAndEnterIsHidReturn() {
        val draft = Draft()
        draft.text = "list files\nand more"
        assertTrue(draft.send().isEmpty())
        assertEquals("list files\nand more", draft.text)
        assertEquals(Composer.HAS_CONTROLS, draft.rejection)
        draft.text = "a".repeat(Composer.MAX_UTF8)
        val fit = draft.send()
        assertEquals(1, fit.size)
        assertEquals("", draft.text)
        assertNull(draft.rejection)
        assertTrue(draft.send().isEmpty())
        draft.text = "a".repeat(Composer.MAX_UTF8 + 1)
        assertTrue(draft.send().isEmpty())
        assertEquals("a".repeat(Composer.MAX_UTF8 + 1), draft.text)
        assertEquals(Composer.TOO_LONG, draft.rejection)
        val emoji = "a".repeat(8190) + "🙂"
        assertTrue(emoji.toByteArray(Charsets.UTF_8).size > Composer.MAX_UTF8)
        assertIs<Composer.Assessment.Rejected>(Composer.assess(emoji))
        draft.text = "pwd"
        val enter = draft.enter()
        assertEquals(Composer.enterEvents(), enter)
        assertEquals("pwd", draft.text)
        @Suppress("UNCHECKED_CAST")
        val down = enter[0]["key"] as Map<String, Any?>
        @Suppress("UNCHECKED_CAST")
        val up = enter[1]["key"] as Map<String, Any?>
        assertEquals(Shortcuts.HID_RETURN, down["hidUsage"])
        assertEquals(true, down["down"])
        assertEquals(0L, down["modifiers"])
        assertEquals(false, up["down"])
        assertFalse(enter.any { it.containsKey("text") })
        val sent = draft.send()
        assertEquals(1, sent.size)
        assertFalse(sent[0].containsKey("key"))
        assertTrue(draft.enter().none { it.containsKey("text") })
    }

    @Test fun stockListOmitsScopeAndScopedListDoesNotOfferTheDesktop() {
        val stock = WindowList.parse("""{"macName":"Mac","windows":[],"active":{"none":{}}}""".toByteArray())!!
        assertNull(stock.scopedWindow)
        assertNull(stock.terminalInput)
        assertFalse(HostScope.isScoped(stock))
        assertTrue(HostScope.wholeHost(stock))
        assertTrue(HostScope.allowsText(stock))
        assertTrue(HostScope.autoDesktop(stock, enabled = true))
        val waiting = WindowList.parse(
            """{"macName":"Mac","windows":[],"active":{"none":{}},"scopedWindow":true}""".toByteArray()
        )!!
        assertEquals(true, waiting.scopedWindow)
        assertNull(waiting.terminalInput)
        assertTrue(HostScope.isScoped(waiting))
        assertFalse(HostScope.wholeHost(waiting))
        assertFalse(HostScope.autoDesktop(waiting, enabled = true))
        assertFalse(HostScope.allowsText(waiting))
        assertEquals(Source.None, waiting.active)
        val live = WindowList.parse(
            """{"macName":"Mac","windows":[{"id":3,"title":"t","appName":"iTerm","bundleID":"com.googlecode.iterm2","width":80,"height":24}],"active":{"window":{"_0":3}},"scopedWindow":true,"terminalInput":1}""".toByteArray()
        )!!
        assertEquals(1, live.terminalInput)
        assertTrue(HostScope.allowsText(live))
        assertFalse(HostScope.allowsText(live.copy(locked = true)))
        assertFalse(HostScope.allowsText(live.copy(terminalInput = null)))
        assertEquals(
            """{"desktop":{}}""",
            Json.write(Source.Desktop.toJson()),
        )
        assertFalse(HostScope.wholeHost(live))
    }

    @Test fun microphoneTimestampRoundTrips() {
        val bytes = Wire.encode(Kind.MICROPHONE, byteArrayOf(3), timestamp = 1234.5)
        val message = MessageReader(bytes.inputStream()).next()!!
        assertEquals(Kind.MICROPHONE, message.kind)
        assertEquals(1234.5, message.timestamp)
        assertEquals(1, message.payload.size)
    }

    @Test fun clipboardIsOptInAndDoesNotEcho() {
        val c = ClipboardClient()
        assertNull(c.onList(1, 0.0))
        val token = ByteArray(16) { it.toByte() }
        assertIs<PasteResult.OptIn>(c.paste("secret", 0.0, token))
        val sub = c.setShare(true, 1.0)
        assertEquals("{}", sub?.decodeToString())
        assertTrue(c.subscribed)
        assertNull(c.setShare(true, 1.1))
        val paste = c.paste("secret", 2.0, token, clipStamp = 1L)
        val sent = assertIs<PasteResult.Send>(paste)
        assertEquals("""{"text":"secret"}""", sent.payload.decodeToString())
        assertNull(c.incoming("""{"text":"secret"}""".toByteArray(), clipStamp = 1L))
        assertEquals("other", c.incoming("""{"text":"other"}""".toByteArray()))
        val stop = c.setShare(false, 3.0)
        assertEquals("""{"stop":true}""", stop?.decodeToString())
        assertFalse(c.subscribed)
        assertNull(c.incoming("""{"text":"later"}""".toByteArray()))
    }

    @Test fun clipboardWritesAMacCopyAfterThePhoneClipboardChanged() {
        val c = ClipboardClient()
        c.share = true
        c.onList(1, 0.0)
        val token = ByteArray(16)
        assertIs<PasteResult.Send>(c.paste("abc", 1.0, token, clipStamp = 100))
        assertNull(c.incoming("""{"text":"abc"}""".toByteArray(), clipStamp = 100))
        assertEquals("abc", c.incoming("""{"text":"abc"}""".toByteArray(), clipStamp = 200))
        assertEquals("abc", c.incoming("""{"text":"abc"}""".toByteArray(), clipStamp = null))
    }

    @Test fun clipboardRateAndReceipt() {
        val c = ClipboardClient()
        c.share = true
        c.streaming = true
        c.onList(1, 0.0)
        val token = ByteArray(16) { 7 }
        repeat(4) { i ->
            assertIs<PasteResult.Send>(c.paste("t$i", 10.0 + i * 0.01, token))
        }
        assertIs<PasteResult.Rate>(c.paste("t5", 10.2, token))
        assertFalse(c.onPong(ByteArray(8), 10.3, 0))
        assertTrue(c.onPong(token, 10.4, 0))
        assertFalse(c.onPong(token, 10.5, 0))
        val late = ClipboardClient()
        late.share = true
        late.streaming = true
        late.onList(1, 0.0)
        late.paste("x", 0.0, token)
        assertFalse(late.onPong(token, 5.0, 0))
    }

    @Test fun clipboardTooLongAndHostSilent() {
        val c = ClipboardClient()
        c.setShare(true, 0.0)
        assertNull(c.onList(null, 0.0))
        assertIs<PasteResult.Unavailable>(c.paste("a", 0.0, ByteArray(16)))
        c.onList(1, 1.0)
        val big = "x".repeat(ClipboardWire.MAX_TEXT_BYTES + 1)
        assertIs<PasteResult.TooLong>(c.paste(big, 2.0, ByteArray(16)))
    }

    @Test fun menusFollowTheStreamedApp() {
        val m = MacMenuModel()
        val sub = m.subscribe()
        assertEquals(mapOf("token" to 1), sub)
        assertNull(m.subscribe())
        val top = """{"version":3,"app":"Code","bundleID":"com.microsoft.VSCode","menus":[
            {"id":"1","title":"File","submenu":true},
            {"id":"2","title":"Edit","submenu":true}]}""".toByteArray()
        val update = assertIs<MenuUpdate.Top>(m.receive(top))
        assertEquals("Code", update.app)
        assertEquals(listOf("File", "Edit"), update.rows.map { it.title })
        val fetch = m.open(update.rows[0])!!
        assertEquals(3, fetch["version"])
        assertEquals("1", fetch["id"])
        assertEquals("File", fetch["title"])
        val items = """{"version":3,"answering":2,"menu":"1","items":[
            {"id":"1.0","title":"New Window","key":"⇧⌘N","enabled":true},
            {"separator":true},
            {"id":"1.2","title":"Close","enabled":false}],"more":0}""".toByteArray()
        val opened = assertIs<MenuUpdate.Items>(m.receive(items))
        assertEquals("1", opened.id)
        assertEquals("New Window", opened.rows[0].title)
        assertEquals("⇧⌘N", opened.rows[0].keyLabel)
        assertTrue(opened.rows[1].separator)
        assertFalse(opened.rows[2].enabled)
        assertIs<MenuPress.Refused>(m.choose(opened.rows[2]))
        val press = assertIs<MenuPress.Send>(m.choose(opened.rows[0]))
        assertEquals("1.0", press.body["id"])
        assertEquals("New Window", press.body["title"])
        val refused = """{"version":3,"answering":${press.body["token"]},"pressed":false,"note":"The menus changed."}""".toByteArray()
        val answer = assertIs<MenuUpdate.Pressed>(m.receive(refused))
        assertFalse(answer.ok)
    }

    @Test fun staleMenuRefusesAPress() {
        val m = MacMenuModel()
        m.subscribe()
        m.receive("""{"version":1,"app":"Code","menus":[{"id":"1","title":"File","submenu":true}],"stale":true,"note":"Not answering."}""".toByteArray())
        val row = m.rows[0]
        assertFalse(row.enabled)
        assertNull(m.open(row))
    }

    @Test fun relativeTrackpadClamps() {
        val c = RelativeCursor()
        val (dx, dy) = TrackpadMath.pointerDelta(10.0, 8.0, 100.0, 80.0)
        c.move(dx, dy)
        assertEquals(0.5 + 10.0 / 100.0 * TrackpadMath.TRAVEL, c.x)
        assertEquals(0.5 + 8.0 / 80.0 * TrackpadMath.TRAVEL, c.y)
        c.move(10.0, 10.0)
        assertEquals(1.0, c.x)
        assertEquals(1.0, c.y)
        val tall = TrackpadMath.verticalSpan(100.0, 400.0)
        assertEquals(100.0 / 1.6, tall)
    }

    @Test fun foldTabletopPutsThePictureAboveTheHinge() {
        val hinge = HingeBand(0, 900, 800, 940, vertical = false, halfOpen = true)
        val layout = FoldPosture.layout(800, 1800, hinge)
        assertEquals(FoldPose.TABLETOP, layout.pose)
        assertEquals(900, layout.picture.height)
        assertEquals(940, layout.controls?.top)
        assertTrue(layout.picture.bottom <= hinge.top)
        assertTrue((layout.controls?.top ?: 0) >= hinge.bottom)
        val flat = FoldPosture.layout(800, 1800, hinge.copy(halfOpen = false, occludes = false, separating = false))
        assertEquals(FoldPose.FULL, flat.pose)
        val cover = FoldPosture.layout(360, 800, null)
        assertEquals(FoldPose.FULL, cover.pose)
        assertEquals(360.0 to 800.0, FoldPosture.viewportDp(cover.picture, 1f))
        val book = FoldPosture.layout(1800, 800, HingeBand(860, 0, 940, 800, vertical = true, halfOpen = true))
        assertEquals(FoldPose.BOOK, book.pose)
        assertTrue(book.picture.right <= 860 || book.picture.left >= 940)
        assertEquals(1.0 to 16384.0, ViewportSize.held(0.2, 1e9))
    }

    @Test fun scopedFitUsesThePicturePaneAfterTheHostOffersIt() {
        val cover = PixelRect(0, 0, 1080, 2400)
        val coverPx = ScopedFit.usablePixels(1080, 2400, cover, ScopedFit.Insets(0, 0, 0, 48), 144, null)
        assertEquals(ScopedFit.Picture(360.0, 736.0), ScopedFit.pictureDp(coverPx, 3f))

        val expanded = FoldPosture.layout(2208, 1768, null).picture
        val expandedPx = ScopedFit.usablePixels(2208, 1768, expanded, ScopedFit.Insets(0, 0, 0, 0), 96, null)
        assertEquals(ScopedFit.Picture(1104.0, 836.0), ScopedFit.pictureDp(expandedPx, 2f))

        val rotated = FoldPosture.layout(1768, 2208, null).picture
        val rotatedPx = ScopedFit.usablePixels(1768, 2208, rotated, ScopedFit.Insets(0, 0, 0, 0), 96, null)
        assertEquals(ScopedFit.Picture(884.0, 1056.0), ScopedFit.pictureDp(rotatedPx, 2f))

        val tabletop = FoldPosture.layout(1080, 2000, HingeBand(0, 900, 1080, 980, vertical = false, halfOpen = true))
        assertEquals(900, tabletop.picture.bottom)
        assertTrue(tabletop.picture.bottom <= 900)
        assertTrue((tabletop.controls?.top ?: 0) >= 980)
        val tablePx = ScopedFit.usablePixels(1080, 2000, tabletop.picture, ScopedFit.Insets(0, 0, 0, 0), 120, null)
        assertEquals(ScopedFit.Picture(540.0, 390.0), ScopedFit.pictureDp(tablePx, 2f))

        val book = FoldPosture.layout(1800, 1000, HingeBand(800, 0, 880, 1000, vertical = true, halfOpen = true))
        assertEquals(880, book.picture.left)
        assertEquals(920, book.picture.width)
        assertEquals(800, book.controls?.right)
        val bookPx = ScopedFit.usablePixels(1800, 1000, book.picture, ScopedFit.Insets(0, 0, 0, 0), book.picture.top, null)
        assertEquals(ScopedFit.Picture(460.0, 500.0), ScopedFit.pictureDp(bookPx, 2f))

        val closedPad = PixelRect(0, 1800, 1080, 2208)
        val imePad = PixelRect(0, 900, 1080, 1308)
        assertEquals(1800, ScopedFit.hostTrackpadTop(closedPad, imePad, cover))
        assertEquals(1800, ScopedFit.hostTrackpadTop(closedPad, null, cover))
        val withPad = ScopedFit.usablePixels(1080, 2400, cover, ScopedFit.Insets(0, 0, 0, 48), 144, 1800)
        val withPadAgain = ScopedFit.usablePixels(1080, 2400, cover, ScopedFit.Insets(0, 0, 0, 48), 144, 1800)
        assertEquals(ScopedFit.Picture(360.0, 552.0), ScopedFit.pictureDp(withPad, 3f))
        assertEquals(withPad, withPadAgain)
        val crease = HingeBand(0, 900, 1080, 980, vertical = false, halfOpen = true, occludes = false)
        val unfolded = FoldPosture.layout(1080, 2000, crease, directTouch = true)
        assertEquals(FoldPose.TABLETOP, FoldPosture.layout(1080, 2000, crease).pose)
        assertEquals(FoldPose.TABLETOP, FoldPosture.layout(1080, 2000, crease.copy(occludes = true, halfOpen = false), directTouch = true).pose)
        assertEquals(FoldPose.TABLETOP, FoldPosture.layout(1080, 2000, crease.copy(occludes = true, halfOpen = false)).pose)
        assertEquals(FoldPose.FULL, unfolded.pose)
        assertNull(unfolded.controls)
        val bookCrease = HingeBand(540, 0, 540, 2000, vertical = true, halfOpen = false,
            occludes = false, separating = true)
        assertEquals(FoldPose.FULL, FoldPosture.layout(1080, 2000, bookCrease, directTouch = true).pose)
        assertEquals(FoldPose.BOOK, FoldPosture.layout(1080, 2000, bookCrease).pose)
        for (direct in listOf(true, false)) {
            assertEquals(FoldPose.FULL, FoldPosture.layout(1080, 2000,
                crease.copy(separating = false), directTouch = direct).pose)
        }
        assertEquals(1080, unfolded.picture.width)
        assertEquals(2000, unfolded.picture.height)
        val creasePx = ScopedFit.usablePixels(1080, 2000, unfolded.picture, ScopedFit.Insets(0, 0, 0, 0), 96, null)
        assertEquals(ScopedFit.Picture(540.0, 952.0), ScopedFit.pictureDp(creasePx, 2f))
        assertFalse(ScopedFit.trackpadEnabled(stored = true, scoped = true, explicit = null))
        assertTrue(ScopedFit.trackpadEnabled(stored = true, scoped = true, explicit = true))
        assertTrue(ScopedFit.trackpadEnabled(stored = true, scoped = false, explicit = null))

        val sidePad = book.controls
        assertEquals(800, sidePad?.right)
        val shovedOntoPicture = PixelRect(book.picture.left, 400, book.picture.right, book.picture.bottom)
        assertNull(ScopedFit.hostTrackpadTop(sidePad, shovedOntoPicture, book.picture))

        val fitted = ScopedFit.pictureDp(withPad, 3f)!!
        assertFalse(ScopedFit.shouldSend(fitted, fitted, negotiated = true, alreadySentFit = true))
        assertTrue(ScopedFit.shouldSend(fitted, fitted, negotiated = true, alreadySentFit = false))
        val turned = ScopedFit.pictureDp(rotatedPx, 2f)!!
        assertTrue(ScopedFit.shouldSend(fitted, turned, negotiated = true, alreadySentFit = true))

        val waiting = WindowList.parse("""{"scopedWindow":true,"scopedViewport":1,"launchID":"L1"}""".toByteArray())!!
        assertTrue(ScopedFit.offered(waiting))
        assertEquals(Source.None, waiting.active)
        val active = WindowList.parse(
            """{"scopedWindow":true,"scopedViewport":1,"launchID":"L1","active":{"window":{"_0":7}}}""".toByteArray()
        )!!
        assertTrue(ScopedFit.offered(active))
        assertTrue(ScopedFit.mayFit(waiting, paired = true, sessionMac = "mac-a", sessionLaunch = null, callbackMac = "mac-a", callbackLaunch = "L1"))
        val wire = Json.write(Payloads.viewport(360.0, 736.0, 120, fitSharedWindow = true))
        assertTrue(wire.contains("\"fitSharedWindow\":true"))
        val desktop = Json.write(Payloads.viewport(800.0, 600.0, 60, virtualDesktopTurn = 1, virtualDesktopCustom = false))
        assertTrue(desktop.contains("\"virtualDesktopTurn\":1"))
        assertTrue(desktop.contains("\"virtualDesktopCustom\":false"))
        val plain = Json.write(Payloads.viewport(800.0, 600.0, 60))
        assertFalse(plain.contains("virtualDesktop"))
    }

    @Test fun pickerUsesTwoLevelsOnlyWhenTheMeasuredPaneIsWideAndTall() {
        assertEquals(WindowBand.WidthClass.EXPANDED, WindowBand.widthClass(840))
        assertEquals(WindowBand.WidthClass.MEDIUM, WindowBand.widthClass(600))
        assertEquals(WindowBand.WidthClass.COMPACT, WindowBand.widthClass(599))
        assertTrue(PickerArrangement.beside(840, 900))
        assertTrue(PickerArrangement.beside(600, 800))
        assertTrue(PickerArrangement.beside(700, 480))
        assertFalse(PickerArrangement.beside(599, 900))
        assertFalse(PickerArrangement.beside(926, 361))
        assertFalse(PickerArrangement.beside(700, 479))
        assertFalse(PickerArrangement.beside(360, 800))
        assertFalse(PickerArrangement.beside(0, 800))
        assertFalse(PickerArrangement.beside(800, 0))
    }

    @Test fun scopedFitRefusesWholeHostStaleMacAndPrematureSend() {
        val stock = WindowList.parse("""{"macName":"Mac"}""".toByteArray())!!
        assertNull(stock.scopedViewport)
        assertFalse(ScopedFit.offered(stock))
        assertFalse(ScopedFit.mayFit(stock, paired = true, sessionMac = "mac-a", sessionLaunch = null, callbackMac = "mac-a", callbackLaunch = null))
        val locked = WindowList.parse("""{"scopedWindow":true,"scopedViewport":1,"locked":true}""".toByteArray())!!
        val older = WindowList.parse("""{"scopedWindow":true,"scopedViewport":0}""".toByteArray())!!
        val missing = WindowList.parse("""{"scopedWindow":true}""".toByteArray())!!
        val whole = WindowList.parse("""{"scopedViewport":1}""".toByteArray())!!
        assertFalse(ScopedFit.offered(locked))
        assertFalse(ScopedFit.offered(older))
        assertFalse(ScopedFit.offered(missing))
        assertFalse(ScopedFit.offered(whole))
        val waiting = WindowList.parse("""{"scopedWindow":true,"scopedViewport":1,"launchID":"L1"}""".toByteArray())!!
        assertFalse(ScopedFit.mayFit(waiting, paired = false, sessionMac = "mac-a", sessionLaunch = null, callbackMac = "mac-a", callbackLaunch = "L1"))
        assertFalse(ScopedFit.mayFit(waiting, paired = true, sessionMac = "mac-a", sessionLaunch = null, callbackMac = "mac-b", callbackLaunch = "L1"))
        assertFalse(ScopedFit.mayFit(waiting, paired = true, sessionMac = "mac-a", sessionLaunch = "L1", callbackMac = "mac-a", callbackLaunch = "L2"))
        assertFalse(ScopedFit.mayFit(null, paired = true, sessionMac = "mac-a", sessionLaunch = null, callbackMac = "mac-a", callbackLaunch = "L1"))
        assertTrue(ScopedFit.mayFit(waiting, paired = true, sessionMac = "mac-a", sessionLaunch = null, callbackMac = "mac-a", callbackLaunch = "L1"))
        assertFalse(ScopedFit.shouldSend(null, ScopedFit.Picture(1.0, 1.0), negotiated = false, alreadySentFit = false))
        val plain = Json.write(Payloads.viewport(360.0, 736.0, 120))
        val explicitOff = Json.write(Payloads.viewport(360.0, 736.0, 120, fitSharedWindow = false))
        assertFalse(plain.contains("fitSharedWindow"))
        assertFalse(explicitOff.contains("fitSharedWindow"))
        val imeOnly = PixelRect(0, 900, 1080, 1400)
        assertNull(ScopedFit.hostTrackpadTop(null, imeOnly, PixelRect(0, 0, 1080, 2400)))

        val token = "a1111111-1111-4111-8111-111111111111"
        val editor = InlineFieldEditor()
        val granted = WindowList.parse(
            """{"windows":[{"id":8}],"active":{"window":{"_0":8}},"scopedWindow":true,"inlineField":{"token":"$token","revision":0}}""".toByteArray()
        )!!
        editor.observe(3, granted)
        editor.change("possibly applied")
        assertNull(editor.acknowledge(3, InlineField.Ack(token, 0, InlineField.Outcome.UNKNOWN)))
        assertFalse(editor.begin())
        assertNull(editor.change("retry"))
        assertTrue(editor.reopen())
        assertEquals("once more", editor.change("once more")?.text)
    }
}
