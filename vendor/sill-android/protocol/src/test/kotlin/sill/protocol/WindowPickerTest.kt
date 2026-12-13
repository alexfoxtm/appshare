package sill.protocol

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * Kind 202 as the phone remembers it. A waiting share stays on the same socket. A consumed choice
 * ends on denial or when the picker key disappears, and the next grant can be chosen.
 */
class WindowPickerTest {
    private val offer = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
    private val first = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
    private val second = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
    private val third = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
    private val mac = "mac-1"

    @Test fun virtualDesktopMarkerIsExactAndKeepsTheActionDetail() {
        assertEquals(1, WindowPicker.exactOne(1))
        assertEquals(1, WindowPicker.exactOne(1L))
        assertEquals(1, WindowPicker.exactOne(1.0))
        assertNull(WindowPicker.exactOne(1.5))
        assertNull(WindowPicker.exactOne("1"))
        val choice = WindowPicker.Choice(first, "Notes", "Notes", detail = WindowPicker.INSTALLED_DETAIL, virtualDesktop = 1)
        assertEquals("Open & share · Virtual Desktop", choice.actionDetail())
        assertEquals(WindowPicker.INSTALLED_DETAIL, choice.detail)
    }

    @Test fun siblingSelectionRequiresTheLiveWindowListScope() {
        val payload = """{"windows":[{"id":41},{"id":42}],"active":{"window":{"_0":41}},
            "scopedWindow":true,"scopedWindowSwitch":"$offer"}"""
        val list = assertNotNull(WindowList.parse(payload.toByteArray()))
        assertEquals(mapOf("window" to mapOf("_0" to 42L), "scopedWindowSwitch" to offer),
            WindowPicker.scopedSelection(list, 42L))
        assertNull(WindowPicker.scopedSelection(list, 41L))
        assertNull(WindowPicker.scopedSelection(list, 43L))
        assertNull(WindowPicker.scopedSelection(list.copy(locked = true), 42L))
        assertNull(WindowPicker.scopedSelection(list.copy(scopedWindowSwitch = null), 42L))
        assertEquals(1, Payloads.hello("test", "1", "Tablet", scopedWindowSwitch = true)["scopedWindowSwitch"])
        assertNull(Payloads.hello("test", "1", "Tablet")["scopedWindowSwitch"])
    }

    @Test fun tabsKeepIdOrderAcrossHostReorderingAndFollowSelection() {
        val payload = """{"windows":[{"id":42,"title":"First"},{"id":41}],"active":{"window":{"_0":41}},
            "scopedWindow":true,"scopedWindowSwitch":"$offer"}"""
        val list = assertNotNull(WindowList.parse(payload.toByteArray()))
        assertEquals(listOf(WindowPicker.Tab(41, "Untitled Window", true), WindowPicker.Tab(42, "First", false)),
            WindowPicker.scopedTabs(list))
        assertEquals(listOf(WindowPicker.Tab(41, "Untitled Window", false), WindowPicker.Tab(42, "First", true)),
            WindowPicker.scopedTabs(list.copy(windows = list.windows.reversed(), active = Source.Window(42))))
        val next = list.copy(windows = list.windows.drop(1) + list.windows.first().copy(id = 43, title = "New"),
            active = Source.Window(43))
        assertEquals(listOf(WindowPicker.Tab(41, "Untitled Window", false), WindowPicker.Tab(43, "New", true)),
            WindowPicker.scopedTabs(next))
        assertEquals(listOf(WindowPicker.Tab(43, "New", true)),
            WindowPicker.scopedTabs(next.copy(windows = next.windows.takeLast(1))))
        assertTrue(WindowPicker.scopedTabs(next.copy(locked = true)).isEmpty())
        assertTrue(WindowPicker.scopedTabs(next.copy(scopedWindowSwitch = null)).isEmpty())
        assertTrue(WindowPicker.scopedTabs(next.copy(scopedWindow = false, active = Source.Desktop)).isEmpty())
    }

    @Test fun pendingSiblingClearsWhenTheTargetIsGoneActiveOrOutOfScope() {
        val payload = """{"windows":[{"id":41},{"id":42}],"active":{"window":{"_0":41}},
            "scopedWindow":true,"scopedWindowSwitch":"$offer"}"""
        val list = assertNotNull(WindowList.parse(payload.toByteArray()))
        assertTrue(WindowPicker.isScopedSwitchPending(42, offer, list))
        assertFalse(WindowPicker.isScopedSwitchPending(42, offer, list.copy(windows = list.windows.take(1))))
        assertFalse(WindowPicker.isScopedSwitchPending(42, offer, list.copy(active = Source.Window(42))))
        assertFalse(WindowPicker.isScopedSwitchPending(42, offer, list.copy(scopedWindowSwitch = first)))
        assertFalse(WindowPicker.isScopedSwitchPending(42, offer, list.copy(scopedWindowSwitch = null)))
        assertFalse(WindowPicker.isScopedSwitchPending(42, offer, list.copy(scopedWindowSwitchFailed = true)))
    }

    @Test fun malformedPickerDoesNotFailTheList() {
        val list = WindowList.parse("""{"macName":"Office","windows":[],"active":{"none":{}},"windowPicker":{"version":9,"state":"ready"}}""".toByteArray())
        assertNotNull(list)
        assertEquals("Office", list.macName)
        assertNull(list.windowPicker)
        val unknown = WindowList.parse("""{"macName":"Office","windows":[],"active":{"none":{}},"windowPicker":{"version":1,"state":"later"}}""".toByteArray())
        assertNotNull(unknown)
        assertNull(unknown.windowPicker)
    }

    @Test fun readyListKeepsScalarCapsAndDropsBidi() {
        val app = "😀".repeat(128)
        val title = "é".repeat(256)
        val parsed = WindowPicker.parse(jsonReady(app, title))
        assertEquals(WindowPicker.Phase.READY, parsed?.phase)
        assertEquals(app, parsed?.choices?.single()?.app)
        assertEquals(title, parsed?.choices?.single()?.title)

        assertEquals(WindowPicker.Phase.AVAILABLE, WindowPicker.parse(jsonReady("😀".repeat(129), "Chat"))?.phase)
        assertEquals(WindowPicker.Phase.AVAILABLE, WindowPicker.parse(jsonReady("Claude", "é".repeat(257)))?.phase)
        assertTrue(WindowPicker.parse(jsonReady("😀".repeat(129), "Chat"))?.choices.orEmpty().isEmpty())

        val spoofed = WindowPicker.parse(jsonReady("Claude\u202Eevil", "Chat\u2066now"))
        assertEquals("Claudeevil — Chatnow", spoofed?.choices?.single()?.row())
        assertFalse(spoofed?.choices?.single()?.row()?.contains("\u202E") == true)

        val duplicated = """{"version":1,"state":"ready","offer":"$offer","choices":[
            {"id":"$first","app":"A","title":"One"},
            {"id":"$first","app":"B","title":"Two"}]}"""
        assertEquals(WindowPicker.Phase.AVAILABLE, WindowPicker.parse(Json.parseObject(duplicated.toByteArray()))?.phase)
    }

    @Test fun tooManyChoicesBecomesAvailable() {
        val choices = (0 until 49).joinToString(",") { i ->
            val id = "ddddddd${i % 10}-dddd-4ddd-8ddd-dddddddddddd".let { base ->
                // 49 unique lowercase ids are not required to fail: the count alone drops the list.
                first
            }
            """{"id":"$id","app":"A","title":"$i"}"""
        }
        val raw = """{"version":1,"state":"ready","offer":"$offer","choices":[$choices]}"""
        val parsed = WindowPicker.parse(Json.parseObject(raw.toByteArray()))
        assertEquals(WindowPicker.Phase.AVAILABLE, parsed?.phase)
        assertTrue(parsed?.choices.orEmpty().isEmpty())
    }

    @Test fun iconsAreRequestedOnlyAfterAdvertisementAndKeepRowsUsableWhenInvalid() {
        val ad = WindowPicker.parse(Json.parseObject("""{"version":1,"state":"available","icons":1}""".toByteArray()))
        val choosing = WindowChoice()
        choosing.observe(list(ad), 0, true, mac)
        assertEquals(true, Json.parseObject(assertNotNull(choosing.request(0)))?.bool("icons"))
        val legacy = WindowChoice()
        legacy.observe(list(advertised("available")), 0, true, mac)
        assertNull(Json.parseObject(assertNotNull(legacy.request(0)))?.bool("icons"))

        val png = "iVBORw0KGgoAAAANSUhEUgAAADgAAAA4CAYAAACohjseAAAAWklEQVR4nO3PsQ0AMAjAMP5/mp6BUnnIHs/O7M/N9QAgIOD9BCAg4L8B1gOsB1gPsB5gPcB6gPUA6wHWA6wHWA+wHmA9wHqA9QDrAdYDrAdYD7AeYD3AeoD1HnXiaOk3zCixAAAAAElFTkSuQmCC"
        val ready = """{"version":1,"state":"ready","offer":"$offer","icons":1,"choices":[
            {"id":"$first","app":"Example","title":"A","appID":"$third","iconPNG":"$png"},
            {"id":"$second","app":"Example","title":"B","appID":"$third","iconPNG":42}]}"""
        val parsed = assertNotNull(WindowPicker.parse(Json.parseObject(ready.toByteArray())))
        val group = WindowPicker.groups(parsed.choices).single()
        assertEquals(png, group.iconPNG)
        assertNotNull(WindowPicker.iconPng(group.iconPNG))
        assertEquals(listOf("A", "B"), group.windows.map(WindowPicker.Choice::rowTitle))
        assertNull(group.windows[1].iconPNG)
        assertNull(WindowPicker.iconPng(png.replace("ADgAAAA4", "AfgAAAA4")))
        assertNull(WindowPicker.iconPng("A".repeat(20_000)))
    }

    @Test fun waitingNoneStillOffersAvailableAndPending() {
        val choice = WindowChoice()
        val waiting = list(advertised("available"), active = Source.None)
        assertFalse(choice.observe(waiting, 0, true, mac))
        assertTrue(choice.offered)
        assertEquals(WindowPicker.Phase.AVAILABLE, choice.phase(0))
        assertNotNull(choice.request(0))
        assertEquals(WindowPicker.Phase.PENDING, choice.phase(1))
        assertFalse(WindowPicker.canSend(list(advertised("available"), active = Source.Desktop)))
        assertFalse(WindowPicker.canSend(list(advertised("available"), scoped = false)))
        assertFalse(WindowPicker.canSend(list(advertised("available"), locked = true)))
        assertTrue(WindowPicker.canSend(waiting))
        assertTrue(choice.observe(list(advertised("available"), active = Source.Desktop), 2, true, mac))
        assertFalse(choice.offered)
    }

    @Test fun waitingGrantThenSecondChoose() {
        val choice = WindowChoice()
        assertFalse(choice.observe(list(ready()), 0, true, mac))
        val firstBody = choice.choose(first, 1_000)
        assertNotNull(firstBody)
        assertEquals("choose", WindowPicker.readCommand(firstBody))
        assertNull(choice.choose(first, 1_100))
        // The offer is consumed. available/pending on the waiting list must not free a second choose.
        assertTrue(choice.observe(list(advertised("available"), active = Source.None), 1_200, true, mac))
        assertNull(choice.choose(first, 1_300))
        assertFalse(choice.succeeded)

        val granted = list(advertised("available"), active = Source.Window(7))
        assertTrue(choice.observe(granted, 2_000, true, mac))
        assertEquals(WindowChoice.Arrival.CONFIRMED, choice.noteStream(granted, mac, 2_000))
        assertTrue(choice.succeeded)
        assertNull(choice.handoffPin)

        val again = ready(offer = second, id = second)
        assertFalse(choice.observe(list(again, active = Source.Window(7)), 3_000, true, mac))
        assertNotNull(choice.choose(second, 3_100))
        assertEquals(WindowChoice.Ending.Switch::class, choice.onGoodbye(Goodbye.WINDOW_SWITCH, 3_200)::class)
    }

    @Test fun deniedOrOmissionWhilePendingIsTerminal() {
        val choice = WindowChoice()
        choice.observe(list(ready(), active = Source.None), 0, true, mac)
        assertNotNull(choice.choose(first, 1_000))
        assertTrue(choice.observe(list(advertised("denied"), active = Source.None), 1_500, true, mac))
        assertEquals(WindowChoice.Arrival.EXPIRED, choice.noteStream(list(advertised("denied"), active = Source.None), mac, 1_500))
        assertFalse(choice.succeeded)
        assertEquals(WindowPicker.Phase.DENIED, choice.phase(1_500))
        assertNull(choice.choose(first, 1_600))
        assertEquals(WindowPicker.Phase.AVAILABLE, choice.phase(1_500 + WindowPicker.DENIED_MS))

        val other = WindowChoice()
        other.observe(list(advertised("available"), active = Source.None), 0, true, mac)
        assertNotNull(other.request(0))
        assertTrue(other.observe(list(null, active = Source.None), 1_000, true, mac))
        assertEquals(WindowChoice.Arrival.EXPIRED, other.noteStream(list(active = Source.None), mac, 1_000))
        assertFalse(other.offered)

        val picked = WindowChoice()
        picked.observe(list(ready(), active = Source.None), 0, true, mac)
        assertNotNull(picked.choose(first, 500))
        assertTrue(picked.observe(list(active = Source.None), 800, true, mac))
        assertFalse(picked.succeeded)
        assertNull(picked.choose(first, 900))
        assertEquals(WindowChoice.Ending.Continue, picked.onSocketFailure(1_000))
    }

    @Test fun waitingChooseExpiresAndCanBeChosenAgain() {
        val choice = WindowChoice()
        choice.observe(list(ready(), active = Source.None), 0, true, mac)
        assertNotNull(choice.choose(first, 1_000))
        assertFalse(choice.grantExpired(1_000 + WindowPicker.GRANT_MS - 1))
        assertTrue(choice.grantExpired(1_000 + WindowPicker.GRANT_MS))
        assertEquals(WindowChoice.Arrival.EXPIRED, choice.noteStream(list(ready(), active = Source.None), mac, 21_000))
        choice.observe(list(ready(offer = second, id = second), active = Source.None), 22_000, true, mac)
        assertNotNull(choice.choose(second, 22_100))
    }

    @Test fun activeSwitchStillNeedsWindowSwitch() {
        val choice = WindowChoice()
        choice.observe(list(ready(), active = Source.Window(4)), 0, true, mac)
        assertNotNull(choice.choose(first, 1_000))
        assertTrue(choice.opening)
        assertTrue(choice.observe(list(ready(), active = Source.Window(4)), 1_100, true, mac))
        assertFalse(choice.succeeded)
        val handoff = choice.onGoodbye(Goodbye.WINDOW_SWITCH, 1_200) as WindowChoice.Ending.Switch
        assertEquals(1_000 + WindowPicker.GRANT_MS, handoff.untilMs)
        val granted = list(advertised("available"), active = Source.Window(9))
        assertEquals(WindowChoice.Arrival.IGNORED, choice.noteStream(list(advertised("available"), active = Source.None), mac, 1_300))
        assertEquals(WindowChoice.Arrival.CONFIRMED, choice.noteStream(granted, mac, 1_400))
        assertTrue(choice.succeeded)
        assertEquals(WindowChoice.Ending.Stop, choice.onGoodbye(Goodbye.WINDOW_SWITCH, 1_500))
        assertEquals(WindowChoice.Ending.Continue, choice.onSocketFailure(1_600))
    }

    @Test fun siblingFollowReusesThePinnedWindowSwitch() {
        val choice = WindowChoice()
        choice.observe(list(advertised("available"), active = Source.Window(4)), 0, true, mac)
        val handoff = choice.onGoodbye(Goodbye.SIBLING_FOLLOW, 500) as WindowChoice.Ending.Switch
        assertEquals(mac, handoff.pin.macID)
        assertEquals(500 + WindowPicker.HANDOFF_MS, handoff.untilMs)
        val sibling = list(advertised("available"), active = Source.Window(9))
        assertEquals(WindowChoice.Arrival.CONFIRMED, choice.noteStream(sibling, mac, 600))

        val waiting = WindowChoice()
        waiting.observe(list(advertised("available"), active = Source.None), 0, true, mac)
        assertEquals(WindowChoice.Ending.Stop, waiting.onGoodbye(Goodbye.SIBLING_FOLLOW, 500))
    }

    @Test fun socketFailureWhileChoosingStopsAndHandoffRetriesOnce() {
        val choice = WindowChoice()
        choice.observe(list(ready(), active = Source.Window(4)), 0, true, mac)
        choice.choose(first, 1_000)
        assertEquals(WindowChoice.Ending.Stop, choice.onSocketFailure(1_100))
        assertEquals(WindowChoice.Ending.Continue, choice.onSocketFailure(1_200))

        val handoff = WindowChoice()
        handoff.observe(list(ready(), active = Source.Window(4)), 0, true, mac)
        handoff.choose(first, 1_000)
        val ending = handoff.onGoodbye(Goodbye.WINDOW_SWITCH, 2_000) as WindowChoice.Ending.Switch
        assertEquals(mac, ending.pin.macID)
        assertEquals(WindowChoice.Ending.RetrySame::class, handoff.onSocketFailure(2_500)::class)
        assertEquals(WindowChoice.Ending.Stop, handoff.onGoodbye(Goodbye.QUIT, 2_600))
        handoff.cancel()
        assertEquals(WindowChoice.Ending.Continue, handoff.onSocketFailure(2_700))
    }

    @Test fun waitingChooseShowsOpeningUntilItIsAdmitted() {
        val choice = WindowChoice()
        choice.observe(list(ready(), active = Source.None), 0, true, mac)
        assertFalse(choice.opening)
        assertNotNull(choice.choose(first, 1_000))
        assertTrue(choice.opening)
        assertEquals(WindowPicker.OPENING, "Opening app…")
        assertNull(choice.localNote)
        val granted = list(advertised("available"), active = Source.Window(9))
        assertEquals(WindowChoice.Arrival.CONFIRMED, choice.noteStream(granted, mac, 1_200))
        assertFalse(choice.opening)
        assertNull(choice.localNote)
        assertTrue(choice.succeeded)
    }

    @Test fun unqueuedChooseSurfacesARefusalAndDoesNotRetry() {
        val choice = WindowChoice()
        choice.observe(list(ready(), active = Source.None), 0, true, mac)
        assertNotNull(choice.choose(first, 1_000))
        choice.releaseUnsent()
        assertFalse(choice.opening)
        assertEquals(WindowPicker.NOT_SENT, choice.localNote)
        assertNull(choice.denialNote)
        assertEquals(WindowPicker.Phase.AVAILABLE, choice.phase(1_100))
        assertNull(choice.choose(first, 1_100))
        choice.acknowledgeNotice()
        assertNull(choice.localNote)
    }

    @Test fun expiredChoiceCanRetryFromWaitingOrStreaming() {
        for (source in listOf(Source.None, Source.Window(4))) {
            val choice = WindowChoice()
            choice.observe(list(ready(), active = source), 0, true, mac)
            assertNotNull(choice.choose(first, 1_000))
            val deadline = 1_000 + WindowPicker.GRANT_MS
            assertFalse(choice.grantExpired(deadline - 1))
            assertTrue(choice.grantExpired(deadline))
            assertFalse(choice.opening)
            assertTrue(choice.offered)
            assertEquals(WindowPicker.TIMED_OUT, choice.localNote)
            val neutral = list(advertised("available"), active = source)
            choice.observe(neutral, deadline, true, mac)
            assertEquals(WindowChoice.Arrival.EXPIRED, choice.noteStream(neutral, mac, deadline))
            val denied = WindowPicker.Advertised(WindowPicker.Phase.DENIED, null, emptyList(), note = "Window closed.")
            val refusal = list(denied, active = source)
            choice.observe(refusal, deadline + 1, true, mac)
            assertEquals(WindowChoice.Arrival.EXPIRED, choice.noteStream(refusal, mac, deadline + 1))
            assertEquals("Window closed.", choice.denialNote)
            assertNull(choice.localNote)
            assertNotNull(choice.request(deadline + 1 + WindowPicker.DENIED_MS))
        }
    }

    @Test fun hostDenialNoteIsNotReplacedByALocalRefusal() {
        val denied = WindowPicker.Advertised(
            WindowPicker.Phase.DENIED, null, emptyList(), note = "Archive has no shareable window.",
        )
        val choice = WindowChoice()
        choice.observe(list(ready(), active = Source.None), 0, true, mac)
        assertNotNull(choice.choose(first, 1_000))
        choice.releaseUnsent()
        assertEquals(WindowPicker.NOT_SENT, choice.localNote)
        assertTrue(choice.observe(list(denied, active = Source.None), 1_200, true, mac))
        assertNull(choice.localNote)
        assertEquals("Archive has no shareable window.", choice.denialNote)
        assertEquals(WindowPicker.Phase.DENIED, choice.phase(1_200))
        assertFalse(choice.grantExpired(1_200 + WindowPicker.GRANT_MS))
        assertEquals("Archive has no shareable window.", choice.denialNote)
    }

    @Test fun unsentChooseDoesNotBecomeAHandoff() {
        val choice = WindowChoice()
        choice.observe(list(ready(), active = Source.Window(4)), 0, true, mac)
        assertNotNull(choice.choose(first, 1_000))
        choice.releaseUnsent()
        assertTrue(choice.offered)
        assertEquals(WindowChoice.Ending.Continue, choice.onSocketFailure(1_100))
        assertEquals(WindowChoice.Ending.Stop, choice.onGoodbye(Goodbye.WINDOW_SWITCH, 1_200))
    }

    @Test fun chooseWindowSlotStaysFirst() {
        val shown = Surfaces.visible(Surfaces.SESSION_MORE, setOf("window", "windowPicker", "trackpadShown"))
        assertEquals("chooseWindow", shown.first().id)
        assertEquals("Choose App", shown.first().label)
        assertFalse(Surfaces.visible(Surfaces.SESSION_MORE, setOf("window")).any { it.id == "chooseWindow" })
    }

    @Test fun readyPageIsOptionalAndZeroBased() {
        val plain = WindowPicker.parse(jsonReady("Notes", "Todo"))
        assertEquals(0, plain?.page)
        assertEquals(1, plain?.pageCount)
        assertNull(plain?.choices?.single()?.appID)

        val paged = WindowPicker.parse(jsonReady("Notes", "Todo", page = 1, pageCount = 3, appID = "com.apple.Notes", kind = "window"))
        assertEquals(WindowPicker.Phase.READY, paged?.phase)
        assertEquals(1, paged?.page)
        assertEquals(3, paged?.pageCount)
        assertEquals("com.apple.Notes", paged?.choices?.single()?.appID)
        assertEquals("window", paged?.choices?.single()?.kind)

        assertEquals(WindowPicker.Phase.AVAILABLE, WindowPicker.parse(jsonReady("Notes", "Todo", page = 1, pageCount = 1))?.phase)
        assertEquals(WindowPicker.Phase.AVAILABLE, WindowPicker.parse(jsonReady("Notes", "Todo", page = 0, pageCount = 0))?.phase)
        assertEquals(WindowPicker.Phase.AVAILABLE, WindowPicker.parse(jsonReady("Notes", "Todo", page = -1, pageCount = 2))?.phase)
        val spoofedId = WindowPicker.parse(jsonReady("Notes", "Todo", appID = "com.apple\u202E.Notes", kind = "win\u2066dow"))
        assertNull(spoofedId?.choices?.single()?.appID)
        assertNull(spoofedId?.choices?.single()?.kind)
        assertEquals("Notes", spoofedId?.choices?.single()?.app)
    }

    @Test fun groupsByProcessAndFallsBackToAppName() {
        val notesA = WindowPicker.Choice(first, "Notes", "A", appID = "pid-notes")
        val notesB = WindowPicker.Choice(second, "Notes", "B", appID = "pid-notes", kind = "window")
        val safari = WindowPicker.Choice(third, "Safari", "Tab", appID = "pid-safari", kind = "window")
        val grouped = WindowPicker.groups(listOf(notesA, safari, notesB))
        assertEquals(listOf("Notes", "Safari"), grouped.map { it.name })
        assertEquals(listOf("A", "B"), grouped[0].windows.map { it.title })
        assertEquals(2, grouped[0].windows.size)

        val flat = WindowPicker.groups(listOf(
            WindowPicker.Choice(first, "Notes", "A"),
            WindowPicker.Choice(second, "Notes", "B"),
            WindowPicker.Choice(third, "Mail", "Inbox"),
        ))
        assertEquals(listOf("Mail", "Notes"), flat.map { it.name })
        assertEquals(2, flat.first { it.name == "Notes" }.windows.size)
    }

    @Test fun detailIsOptionalAndDoesNotDropTheRow() {
        val absent = WindowPicker.parse(jsonReady("Claude", "", kind = WindowPicker.APP_KIND))
        assertEquals(WindowPicker.Phase.READY, absent?.phase)
        assertNull(absent?.choices?.single()?.detail)
        assertEquals("", absent?.choices?.single()?.title)
        assertEquals(WindowPicker.APP_KIND, absent?.choices?.single()?.kind)

        val hidden = WindowPicker.parse(jsonReady("Claude", "", kind = WindowPicker.APP_KIND, detail = "Hidden"))
        assertEquals("Hidden", hidden?.choices?.single()?.detail)

        val cleared = WindowPicker.parse(jsonReady("Claude", "Chat", kind = WindowPicker.WINDOW_KIND, detail = "  \u202E  "))
        assertEquals(WindowPicker.Phase.READY, cleared?.phase)
        assertNull(cleared?.choices?.single()?.detail)
        assertEquals("Chat", cleared?.choices?.single()?.title)

        val tooLong = WindowPicker.parse(jsonReady("Claude", "Chat", detail = "H".repeat(WindowPicker.MAX_DETAIL + 1)))
        assertEquals(WindowPicker.Phase.READY, tooLong?.phase)
        assertEquals("Chat", tooLong?.choices?.single()?.title)
        assertNull(tooLong?.choices?.single()?.detail)
    }

    @Test fun appRowDoesNotInventAClosedWindow() {
        val fallback = WindowPicker.Choice(first, "Claude", "", kind = WindowPicker.APP_KIND, detail = null)
        val legacy = WindowPicker.Choice(second, "Claude", "No open window", kind = WindowPicker.APP_KIND, detail = "No open window")
        val legacyTitleOnly = WindowPicker.Choice(third, "Mail", "No open window", kind = WindowPicker.APP_KIND)
        val hidden = WindowPicker.Choice(first, "Zed", "Hidden app", kind = WindowPicker.APP_KIND, detail = "Hidden")
        val hiddenDetailOnly = WindowPicker.Choice(second, "Zed", "", kind = WindowPicker.APP_KIND, detail = "Hidden")
        val document = WindowPicker.Choice(third, "Claude", "No open window", kind = WindowPicker.WINDOW_KIND)
        val untitled = WindowPicker.Choice(first, "Code", "", kind = WindowPicker.WINDOW_KIND)
        val sameName = WindowPicker.Choice(second, "Notes", "Notes", kind = WindowPicker.WINDOW_KIND)
        val minimized = WindowPicker.Choice(third, "Notes", "Notes", kind = WindowPicker.WINDOW_KIND, detail = "Minimized")
        val chat = WindowPicker.Choice(first, "Claude", "Chat", kind = WindowPicker.WINDOW_KIND)
        val olderWindow = WindowPicker.Choice(second, "Claude", "No open window")

        assertNull(WindowPicker.rowDetail(group(fallback)))
        assertNull(WindowPicker.rowDetail(group(legacy)))
        assertNull(WindowPicker.rowDetail(group(legacyTitleOnly)))
        assertEquals("Hidden", WindowPicker.rowDetail(group(hidden)))
        assertEquals("Hidden", WindowPicker.rowDetail(group(hiddenDetailOnly)))
        assertEquals("No open window", WindowPicker.rowDetail(group(document)))
        assertEquals("Untitled Window", WindowPicker.rowDetail(group(untitled)))
        assertNull(WindowPicker.rowDetail(group(sameName)))
        assertEquals("Minimized", WindowPicker.rowDetail(group(minimized)))
        assertEquals("Chat", WindowPicker.rowDetail(group(chat)))
        assertEquals("No open window", WindowPicker.rowDetail(group(olderWindow)))

        assertEquals("Claude", fallback.rowTitle())
        assertEquals("Claude", legacy.rowTitle())
        assertEquals("Open App", WindowPicker.Choice(first, "", "", kind = WindowPicker.APP_KIND).rowTitle())
        assertEquals("No open window", document.rowTitle())
        assertEquals("Untitled Window", untitled.rowTitle())

        val several = WindowPicker.AppGroup("name:Claude", "Claude", listOf(chat, document))
        assertEquals("2 windows", WindowPicker.rowDetail(several))
        val grouped = WindowPicker.groups(listOf(fallback, legacy, hiddenDetailOnly))
        assertEquals(listOf("Claude", "Zed"), grouped.map { it.name })
        assertEquals(2, grouped.first().windows.size)
    }

    @Test fun pageRequestRevalidatesTheCurrentOffer() {
        val firstBody = WindowPicker.requestBody()
        val parsed = Json.parseObject(firstBody)
        assertEquals("request", parsed?.str("action"))
        assertFalse(parsed!!.containsKey("page"))
        assertFalse(parsed.containsKey("offer"))
        assertEquals("request", WindowPicker.readCommand(firstBody))

        val pageBody = WindowPicker.requestPageBody(1, offer)
        assertNotNull(pageBody)
        val page = Json.parseObject(pageBody)
        assertEquals(1L, page?.long("page"))
        assertEquals(offer, page?.str("offer"))
        assertEquals("request", WindowPicker.readCommand(pageBody))
        assertNull(WindowPicker.readCommand(Json.bytes(linkedMapOf("action" to "request", "page" to 1))))
        assertNull(WindowPicker.readCommand(Json.bytes(linkedMapOf("action" to "request", "offer" to offer))))
        assertNull(WindowPicker.requestPageBody(1, "not-a-token"))

        val choice = WindowChoice()
        assertFalse(choice.observe(list(ready(page = 0, pageCount = 2)), 0, true, mac))
        assertNull(choice.request(100))
        assertNull(choice.requestPage(1, second, 200))
        assertNull(choice.requestPage(0, offer, 200))
        val turned = choice.requestPage(1, offer, 200)
        assertNotNull(turned)
        assertEquals("request", WindowPicker.readCommand(turned))
        assertEquals(1, choice.requestedPage)
        assertEquals(WindowPicker.Phase.READY, choice.phase(200))
        assertEquals(offer, choice.offer(200))

        assertTrue(choice.observe(list(ready(offer = second, id = second, page = 0, pageCount = 2)), 1_000, true, mac))
        assertNull(choice.requestedPage)
        assertNull(choice.requestPage(1, offer, 5_000))
        val next = assertNotNull(choice.requestPage(1, second, 5_000))
        assertEquals(second, Json.parseObject(next)?.str("offer"))
        choice.abandonPage()
        assertNull(choice.requestedPage)
        assertNotNull(choice.choose(second, 9_000))

        val empty = WindowChoice()
        empty.observe(list(WindowPicker.Advertised(WindowPicker.Phase.READY, offer, emptyList())), 0, true, mac)
        assertNotNull(empty.request(0))
        assertEquals(WindowPicker.Phase.PENDING, empty.phase(1))
    }

    @Test fun laterWindowPagesStayChoosableUntilTheOfferChanges() {
        val obsidianA = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee"
        val obsidianB = "ffffffff-ffff-4fff-8fff-ffffffffffff"
        val obsidianC = "99999999-9999-4999-8999-999999999999"
        val safari = "12121212-1212-4121-8121-121212121212"
        val page0 = WindowPicker.Advertised(
            WindowPicker.Phase.READY, offer, listOf(
                WindowPicker.Choice(first, "Claude", "Chat", kind = WindowPicker.WINDOW_KIND),
                WindowPicker.Choice(obsidianA, "Obsidian", "One", kind = WindowPicker.WINDOW_KIND, detail = "Minimized"),
                WindowPicker.Choice(obsidianB, "Obsidian", "Two", kind = WindowPicker.WINDOW_KIND, detail = "Minimized"),
                WindowPicker.Choice(obsidianC, "Obsidian", "Three", kind = WindowPicker.WINDOW_KIND, detail = "Minimized"),
            ),
            page = 0, pageCount = 2,
        )
        val page1 = page0.copy(
            choices = listOf(WindowPicker.Choice(safari, "Safari", "Start", kind = WindowPicker.WINDOW_KIND)),
            page = 1,
        )
        val choice = WindowChoice()
        assertFalse(choice.observe(list(page0), 0, true, mac))
        assertEquals(listOf(first, obsidianA, obsidianB, obsidianC), choice.choices(0).map { it.id })
        assertEquals(0, choice.page(0))
        assertNotNull(choice.requestPage(1, offer, 10))
        assertFalse(choice.observe(list(page1), 20, true, mac))
        assertNull(choice.requestedPage)
        assertEquals(1, choice.page(20))
        assertEquals(listOf(first, obsidianA, obsidianB, obsidianC, safari), choice.choices(20).map { it.id })
        assertNotNull(choice.requestPage(0, offer, 30))

        val replaced = page0.copy(
            choices = listOf(WindowPicker.Choice(first, "Claude", "Chat", kind = WindowPicker.WINDOW_KIND)),
            page = 0, pageCount = 1,
        )
        assertFalse(choice.observe(list(replaced), 40, true, mac))
        assertNull(choice.requestedPage)
        assertEquals(listOf(first), choice.choices(40).map { it.id })
        assertNull(choice.choose(safari, 50))

        val installed = page0.copy(
            choices = listOf(WindowPicker.Choice(third, "Mail", "", kind = WindowPicker.INSTALLED_KIND)),
            page = 0, pageCount = 1, installedCatalog = true,
        )
        assertFalse(choice.observe(list(installed), 60, true, mac))
        assertEquals(listOf(third), choice.choices(60).map { it.id })
        assertNull(choice.choose(first, 65))

        val other = WindowPicker.Advertised(
            WindowPicker.Phase.READY, second,
            listOf(WindowPicker.Choice(safari, "Safari", "Start", kind = WindowPicker.WINDOW_KIND)),
            page = 0, pageCount = 1,
        )
        assertTrue(choice.observe(list(other), 70, true, mac))
        assertEquals(listOf(safari), choice.choices(70).map { it.id })
        assertNotNull(choice.choose(safari, 80))
    }

    @Test fun recentSharedAppMatchesLiveOfferByStableBundleId() {
        val raw = """{"version":1,"state":"ready","offer":"$offer","choices":[
            {"id":"$first","app":"Notes","title":"Draft","appID":"$third","bundleID":"com.apple.Notes"},
            {"id":"$second","app":"Claude","title":"Chat","appID":"$second","bundleID":"com.anthropic.claudefordesktop"}]}"""
        val parsed = assertNotNull(WindowPicker.parse(Json.parseObject(raw.toByteArray())))
        val groups = WindowPicker.groups(parsed.choices)
        val suggested = RecentSharedApp.suggested(groups, "com.anthropic.claudefordesktop")
        assertEquals("Claude", suggested?.name)
        assertEquals(second, suggested?.windows?.single()?.id)
        val granted = WindowList(
            "Mac", listOf(WindowInfo(7, "Chat", "Claude", "com.anthropic.claudefordesktop", 800, 600)),
            Source.Window(7), "L1", null, null, null, null, scopedWindow = true,
        )
        assertNull(granted.locked)
        assertTrue(RecentSharedApp.canSuggest(granted))
        assertEquals("com.anthropic.claudefordesktop", RecentSharedApp.confirmed(granted, paired = true))
    }

    @Test fun recentSharedAppRejectsMalformedUnpairedLockedAndOldHostChoices() {
        val raw = """{"version":1,"state":"ready","offer":"$offer","choices":[
            {"id":"$first","app":"Legacy","title":"Doc"},
            {"id":"$second","app":"Bad","title":"Doc","bundleID":"bad id\n"}]}"""
        val parsed = assertNotNull(WindowPicker.parse(Json.parseObject(raw.toByteArray())))
        assertEquals(2, parsed.choices.size)
        assertNull(parsed.choices[0].bundleID)
        assertNull(parsed.choices[1].bundleID)
        assertNull(RecentSharedApp.suggested(WindowPicker.groups(parsed.choices), "com.apple.Notes"))
        val granted = WindowList(
            "Mac", listOf(WindowInfo(7, "Chat", "Claude", "com.anthropic.claudefordesktop", 800, 600)),
            Source.Window(7), "L1", null, null, null, null, scopedWindow = true,
        )
        assertFalse(RecentSharedApp.canSuggest(null))
        assertFalse(RecentSharedApp.canSuggest(granted.copy(locked = true)))
        assertNull(RecentSharedApp.confirmed(granted, paired = false))
        assertNull(RecentSharedApp.confirmed(granted.copy(locked = true), paired = true))
        assertNull(RecentSharedApp.confirmed(granted.copy(active = Source.None), paired = true))
    }

    @Test fun reopenLastSharedNegotiatesOptInAndSurfacesClosedAppOnPageZero() {
        val advertised = WindowPicker.parse(Json.parseObject(
            """{"version":1,"state":"available","icons":1,"reopenLast":1}""".toByteArray(),
        ))
        assertTrue(advertised?.supportsReopenLast == true)
        val choice = WindowChoice()
        choice.observe(list(advertised, active = Source.None), 0, true, mac)
        assertTrue(choice.supportsReopenLast)
        val reqBody = assertNotNull(choice.request(0))
        assertEquals("request", WindowPicker.readCommand(reqBody))
        assertEquals(true, Json.parseObject(reqBody)?.bool("reopenLast"))
        assertEquals(true, Json.parseObject(reqBody)?.bool("icons"))

        // Legacy host omits reopenLast -> viewer must not opt in.
        val legacyChoice = WindowChoice()
        legacyChoice.observe(list(advertised("available"), active = Source.None), 0, true, mac)
        assertFalse(legacyChoice.supportsReopenLast)
        val legacyReq = assertNotNull(legacyChoice.request(0))
        assertNull(Json.parseObject(legacyReq)?.bool("reopenLast"))

        // Closed last-shared app appears on page 0 even with zero running apps and sends only opaque UUIDs.
        val readyClosed = """{"version":1,"state":"ready","offer":"$offer","page":0,"pageCount":1,"icons":1,"reopenLast":1,"choices":[
            {"id":"$first","app":"Claude","title":"","kind":"reopen","appID":"$third","detail":"Closed · Open & share","bundleID":"com.anthropic.claudefordesktop"}]}"""
        val parsed = assertNotNull(WindowPicker.parse(Json.parseObject(readyClosed.toByteArray())))
        assertEquals(WindowPicker.Phase.READY, parsed.phase)
        val groups = WindowPicker.groups(parsed.choices)
        val suggested = assertNotNull(RecentSharedApp.suggested(groups, null, page = 0, supportsReopenLast = true))
        assertEquals("Claude", suggested.name)
        assertEquals(WindowPicker.REOPEN_DETAIL, WindowPicker.rowDetail(suggested))
        assertNull(RecentSharedApp.suggested(groups, null, page = 1, supportsReopenLast = true))
        assertNull(RecentSharedApp.suggested(groups, null, page = 0, supportsReopenLast = false))

        choice.observe(list(parsed, active = Source.None), 100, true, mac)
        val chooseBody = assertNotNull(choice.choose(first, 200))
        val chosenJson = assertNotNull(Json.parseObject(chooseBody))
        assertEquals("choose", chosenJson.str("action"))
        assertEquals(offer, chosenJson.str("offer"))
        assertEquals(first, chosenJson.str("id"))
        assertFalse(chosenJson.containsKey("bundleID"))
        assertFalse(chosenJson.containsKey("reopenLast"))
    }

    @Test fun reopenLastSharedFailsClosedOnUnnegotiatedPageOverflowOrMalformedCommand() {
        val unnegotiated = """{"version":1,"state":"ready","offer":"$offer","page":0,"pageCount":1,"choices":[
            {"id":"$first","app":"Claude","title":"","kind":"reopen"}]}"""
        assertEquals(WindowPicker.Phase.AVAILABLE, WindowPicker.parse(Json.parseObject(unnegotiated.toByteArray()))?.phase)

        val wrongPage = """{"version":1,"state":"ready","offer":"$offer","page":1,"pageCount":2,"reopenLast":1,"choices":[
            {"id":"$first","app":"Claude","title":"","kind":"reopen"}]}"""
        assertEquals(WindowPicker.Phase.AVAILABLE, WindowPicker.parse(Json.parseObject(wrongPage.toByteArray()))?.phase)

        val duplicateReopen = """{"version":1,"state":"ready","offer":"$offer","page":0,"pageCount":1,"reopenLast":1,"choices":[
            {"id":"$first","app":"Claude","title":"","kind":"reopen"},
            {"id":"$second","app":"Notes","title":"","kind":"reopen"}]}"""
        assertEquals(WindowPicker.Phase.AVAILABLE, WindowPicker.parse(Json.parseObject(duplicateReopen.toByteArray()))?.phase)

        assertNull(WindowPicker.readCommand(Json.bytes(linkedMapOf("action" to "request", "reopenLast" to "yes"))))
        assertNull(WindowPicker.readCommand(Json.bytes(linkedMapOf("action" to "choose", "offer" to offer, "id" to first, "reopenLast" to true))))
    }

    @Test fun installedCatalogOptsInPerFreshRequestAndDropsStaleOrUnnegotiatedRows() {
        val available = assertNotNull(WindowPicker.parse(Json.parseObject(
            """{"version":1,"state":"available","icons":1,"reopenLast":1,"allApps":1}""".toByteArray(),
        )))
        assertTrue(available.supportsAllApps)
        assertFalse(available.installedCatalog)
        assertFalse(available.ignored)

        val plain = WindowChoice()
        plain.observe(list(advertised("available"), active = Source.None), 0, true, mac)
        assertNull(plain.request(0, installed = true))

        val spaced = WindowChoice()
        spaced.observe(list(available, active = Source.None), 0, true, mac)
        assertNotNull(spaced.request(0))
        val emptyRunning = assertNotNull(WindowPicker.parse(Json.parseObject(
            """{"version":1,"state":"ready","offer":"$offer","page":0,"pageCount":1,"icons":1,"reopenLast":1,"allApps":1,"choices":[]}""".toByteArray(),
        )))
        spaced.observe(list(emptyRunning, active = Source.None), 50, true, mac)
        assertNull(spaced.request(500))
        val otherCatalog = assertNotNull(spaced.request(500, installed = true))
        val otherJson = assertNotNull(Json.parseObject(otherCatalog))
        assertEquals(true, otherJson.bool("allApps"))
        assertFalse(otherJson.containsKey("reopenLast"))
        assertFalse(otherJson.containsKey("offer"))
        assertFalse(otherJson.containsKey("page"))

        assertNull(WindowPicker.readCommand(Json.bytes(linkedMapOf(
            "action" to "request", "allApps" to true, "offer" to offer,
        ))))
        assertNull(WindowPicker.readCommand(Json.bytes(linkedMapOf(
            "action" to "request", "allApps" to true, "page" to 1,
        ))))
        assertEquals("request", WindowPicker.readCommand(Json.bytes(linkedMapOf(
            "action" to "request", "allApps" to true, "page" to 0,
        ))))
        assertNull(WindowPicker.readCommand(Json.bytes(linkedMapOf(
            "action" to "choose", "offer" to offer, "id" to first, "allApps" to true,
        ))))

        val bareInstalled = assertNotNull(WindowPicker.parse(Json.parseObject(
            """{"version":1,"state":"ready","offer":"$offer","choices":[{"id":"$first","app":"Notes","title":"","kind":"installed"}]}""".toByteArray(),
        )))
        assertEquals(WindowPicker.Phase.AVAILABLE, bareInstalled.phase)
        assertTrue(bareInstalled.choices.isEmpty())
        val reopenOnInstalled = assertNotNull(WindowPicker.parse(Json.parseObject(
            """{"version":1,"state":"ready","catalog":"installed","allApps":1,"offer":"$offer","choices":[{"id":"$first","app":"Notes","title":"","kind":"reopen"}]}""".toByteArray(),
        )))
        assertEquals(WindowPicker.Phase.AVAILABLE, reopenOnInstalled.phase)
        val illegal = assertNotNull(WindowPicker.parse(Json.parseObject(
            """{"version":1,"state":"ready","catalog":"other","allApps":1,"offer":"$offer","choices":[]}""".toByteArray(),
        )))
        assertTrue(illegal.ignored)
        assertEquals(WindowPicker.Phase.AVAILABLE, illegal.phase)
        assertTrue(illegal.supportsAllApps)

        val choice = WindowChoice()
        choice.observe(list(available, active = Source.None), 0, true, mac)
        val running = assertNotNull(choice.request(0))
        val runningJson = assertNotNull(Json.parseObject(running))
        assertEquals("request", WindowPicker.readCommand(running))
        assertFalse(runningJson.containsKey("allApps"))
        assertEquals(true, runningJson.bool("icons"))
        assertEquals(true, runningJson.bool("reopenLast"))
        assertNull(choice.request(0, installed = true))

        val runningReady = assertNotNull(WindowPicker.parse(Json.parseObject(
            """{"version":1,"state":"ready","offer":"$offer","page":0,"pageCount":2,"icons":1,"reopenLast":1,"allApps":1,"choices":[{"id":"$first","app":"Notes","title":"Draft","kind":"window","appID":"$third","bundleID":"com.apple.Notes"}]}""".toByteArray(),
        )))
        assertFalse(choice.observe(list(runningReady, active = Source.None), 50, true, mac))
        assertEquals(WindowPicker.Phase.READY, choice.phase(50))
        assertFalse(choice.showsInstalled(50))
        val turned = assertNotNull(choice.requestPage(1, offer, 60))
        assertFalse(assertNotNull(Json.parseObject(turned)).containsKey("allApps"))
        assertEquals(1, choice.requestedPage)
        assertFalse(choice.observe(list(runningReady, active = Source.None), 70, true, mac))
        assertEquals(1, choice.requestedPage)
        assertEquals(offer, choice.offer(70))
        assertTrue(choice.observe(list(runningReady.copy(offer = second), active = Source.None), 80, true, mac))
        assertNull(choice.requestedPage)
        assertEquals(second, choice.offer(80))

        assertFalse(choice.observe(list(runningReady.copy(offer = second), active = Source.None), 100, true, mac))
        val installedBody = assertNotNull(choice.request(100, installed = true))
        val installedJson = assertNotNull(Json.parseObject(installedBody))
        assertEquals(true, installedJson.bool("allApps"))
        assertEquals(true, installedJson.bool("icons"))
        assertFalse(installedJson.containsKey("reopenLast"))
        assertFalse(installedJson.containsKey("offer"))
        assertFalse(installedJson.containsKey("page"))
        assertFalse(choice.observe(list(runningReady, active = Source.None), 150, true, mac))
        assertEquals(WindowPicker.Phase.PENDING, choice.phase(150))
        assertTrue(choice.choices(150).isEmpty())
        assertTrue(choice.showsInstalled(150))

        val installedReady = assertNotNull(WindowPicker.parse(Json.parseObject(
            """{"version":1,"state":"ready","catalog":"installed","offer":"$offer","page":0,"pageCount":1,"icons":1,"allApps":1,"choices":[{"id":"$first","app":"Notes","title":"","kind":"installed","bundleID":"com.apple.Notes","detail":"Open & share"}]}""".toByteArray(),
        )))
        assertTrue(installedReady.installedCatalog)
        val installedGroups = WindowPicker.groups(installedReady.choices)
        assertEquals(WindowPicker.INSTALLED_DETAIL, WindowPicker.rowDetail(installedGroups.single()))
        assertNull(RecentSharedApp.suggested(installedGroups, null, page = 0, supportsReopenLast = true))
        assertNull(RecentSharedApp.suggested(installedGroups, null, page = 0, supportsReopenLast = false))
        val split = WindowPicker.groups(listOf(
            WindowPicker.Choice(first, "Notes", "Draft", appID = third, kind = WindowPicker.WINDOW_KIND, bundleID = "com.apple.Notes"),
            WindowPicker.Choice(second, "Notes", "", kind = WindowPicker.INSTALLED_KIND, bundleID = "com.apple.Notes"),
        ))
        assertEquals(2, split.size)
        choice.observe(list(installedReady, active = Source.None), 200, true, mac)
        assertTrue(choice.showsInstalled(200))
        assertEquals(first, choice.choices(200).single().id)
        assertFalse(choice.observe(list(illegal, active = Source.None), 250, true, mac))
        assertEquals(WindowPicker.Phase.READY, choice.phase(250))
        assertEquals(first, choice.choices(250).single().id)

        choice.clearOutstandingInput()
        assertEquals(WindowPicker.Phase.AVAILABLE, choice.phase(300))
        assertTrue(choice.supportsAllApps)
        assertTrue(choice.choices(300).isEmpty())
        assertFalse(choice.observe(list(installedReady, active = Source.None), 400, true, mac))
        assertEquals(WindowPicker.Phase.AVAILABLE, choice.phase(400))
        assertTrue(choice.choices(400).isEmpty())
        assertTrue(choice.supportsAllApps)
        assertNull(choice.request(1_599, installed = true))
        assertNotNull(choice.request(1_600, installed = true))
        assertEquals(WindowPicker.Phase.PENDING, choice.phase(19_599))
        assertEquals(WindowPicker.Phase.DENIED, choice.phase(19_600))
        assertEquals(WindowPicker.Phase.AVAILABLE, choice.phase(22_600))

        val locked = WindowChoice()
        locked.observe(list(available, active = Source.None), 0, true, mac)
        assertNotNull(locked.request(0, installed = true))
        locked.observe(list(installedReady, active = Source.None), 50, true, mac)
        assertTrue(locked.observe(list(installedReady, active = Source.None, locked = true), 100, true, mac))
        assertFalse(locked.offered)
        assertFalse(locked.observe(list(installedReady, active = Source.None), 200, true, mac))
        assertEquals(WindowPicker.Phase.AVAILABLE, locked.phase(200))
        assertTrue(locked.supportsAllApps)
        assertTrue(locked.choices(200).isEmpty())
        assertNotNull(locked.request(1_500, installed = true))
    }

    @Test fun namedOfferSearchFiltersTheHostSnapshotAndDropsStaleReplies() {
        val notes = listOf(
            Triple(first, "Café Notes", "Draft"),
            Triple(second, "Café Notes", "Budget"),
            Triple(third, "Mail", "Inbox"),
        )
        val opened = searchReady(notes)
        assertTrue(opened.supportsSearch)
        assertNull(opened.query)

        val choice = WindowChoice()
        choice.observe(list(advertised("available"), active = Source.None), 0, true, mac)
        assertFalse(choice.supportsSearch)
        assertNull(choice.requestQuery("cafe", 1))

        choice.observe(list(opened, active = Source.None), 10, true, mac)
        assertEquals(WindowPicker.Phase.READY, choice.phase(10))
        assertTrue(choice.supportsSearch)
        assertEquals("", choice.echoedQuery(10))
        assertEquals(listOf(first, second, third), choice.choices(10).map { it.id })

        val body = assertNotNull(choice.requestQuery("cafe", 20))
        assertEquals("request", WindowPicker.readCommand(body))
        assertTrue(body.decodeToString().contains("\"query\":\"cafe\""))
        assertTrue(body.decodeToString().contains("\"offer\":\"$offer\""))
        assertTrue(body.decodeToString().contains("\"page\":0"))
        assertTrue(choice.searchOutstanding())
        assertNull(choice.choose(first, 21))
        assertEquals(WindowPicker.Phase.READY, choice.phase(21))
        assertEquals(3, choice.choices(21).size)

        val staleOffer = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee"
        val stale = searchReady(
            listOf(Triple(first, "Café Notes", "Draft")),
            query = "cafe",
            offer = staleOffer,
        )
        assertFalse(choice.observe(list(stale, active = Source.None), 30, true, mac))
        assertTrue(choice.searchOutstanding())
        assertEquals(3, choice.choices(30).size)

        val mismatch = searchReady(listOf(Triple(third, "Mail", "Inbox")), query = "mail")
        assertFalse(choice.observe(list(mismatch, active = Source.None), 40, true, mac))
        assertTrue(choice.searchOutstanding())
        assertEquals(listOf(first, second, third), choice.choices(40).map { it.id })

        val echo = searchReady(
            listOf(Triple(first, "Café Notes", "Draft"), Triple(second, "Café Notes", "Budget")),
            query = "cafe",
        )
        assertFalse(choice.observe(list(echo, active = Source.None), 50, true, mac))
        assertFalse(choice.searchOutstanding())
        assertEquals("cafe", choice.echoedQuery(50))
        assertEquals(listOf(first, second), choice.choices(50).map { it.id })
        assertNull(choice.choose(third, 51))
        assertEquals(WindowPicker.Phase.READY, choice.phase(51))

        val late = searchReady(listOf(Triple(third, "Mail", "Inbox")), query = "mail")
        assertFalse(choice.observe(list(late, active = Source.None), 60, true, mac))
        assertEquals("cafe", choice.echoedQuery(60))
        assertEquals(listOf(first, second), choice.choices(60).map { it.id })

        val clear = assertNotNull(choice.requestQuery("", 70))
        assertTrue(clear.decodeToString().contains("\"query\":\"\""))
        choice.observe(list(searchReady(notes, query = ""), active = Source.None), 80, true, mac)
        assertEquals("", choice.echoedQuery(80))
        assertEquals(3, choice.choices(80).size)
        assertFalse(choice.searchOutstanding())

        assertNull(choice.requestQuery("a\n", 90))
        assertEquals(WindowPicker.SEARCH_INVALID, choice.searchFailure)
        assertEquals(3, choice.choices(90).size)
        assertNull(choice.requestQuery("x".repeat(129), 91))

        assertNotNull(choice.requestQuery("mail", 100))
        assertTrue(choice.searchOutstanding())
        choice.failUnsentQuery()
        assertFalse(choice.searchOutstanding())
        assertEquals(WindowPicker.SEARCH_FAILED, choice.searchFailure)
        assertEquals(3, choice.choices(100).size)

        assertNotNull(choice.requestQuery("mail", 110))
        assertFalse(choice.expireSearch(110 + WindowPicker.SEARCH_MS - 1))
        assertTrue(choice.expireSearch(110 + WindowPicker.SEARCH_MS))
        assertFalse(choice.searchOutstanding())
        assertEquals(WindowPicker.SEARCH_FAILED, choice.searchFailure)
        assertEquals(listOf(first, second, third), choice.choices(120).map { it.id })

        val lookup = assertNotNull(choice.request(200, installed = true))
        assertEquals("request", WindowPicker.readCommand(lookup))
        assertFalse(lookup.decodeToString().contains("\"query\""))
        assertEquals(WindowPicker.Phase.PENDING, choice.phase(200))
        val leftover = searchReady(
            listOf(Triple(first, "Café Notes", "Draft")),
            query = "cafe",
            installed = true,
        )
        assertFalse(choice.observe(list(leftover, active = Source.None), 210, true, mac))
        assertEquals(WindowPicker.Phase.PENDING, choice.phase(210))
        assertTrue(choice.choices(210).isEmpty())

        assertNull(WindowPicker.readCommand("""{"action":"request","query":"cafe"}""".toByteArray()))
        assertNull(WindowPicker.readCommand("""{"action":"choose","offer":"$offer","id":"$first","query":""}""".toByteArray()))
        assertNull(WindowPicker.readCommand("""{"action":"request","offer":"$offer","query":"a\n"}""".toByteArray()))
        assertNull(WindowPicker.readCommand(
            """{"action":"request","offer":"$offer","page":0,"query":"${"y".repeat(129)}"}""".toByteArray(),
        ))
        assertEquals(
            "request",
            WindowPicker.readCommand("""{"action":"request","offer":"$offer","query":""}""".toByteArray()),
        )

        val memory = WindowChoice()
        memory.observe(list(advertised("available"), active = Source.None), 0, true, mac)
        memory.observe(list(opened, active = Source.None), 1, true, mac)
        assertTrue(memory.supportsSearch)
        val quiet = searchReady(listOf(Triple(first, "Café Notes", "Draft")), search = false, allApps = false)
        assertFalse(quiet.supportsSearch)
        assertNull(quiet.query)
        assertFalse(memory.observe(list(quiet, active = Source.None), 2, true, mac))
        assertTrue(memory.supportsSearch)
        assertEquals(first, memory.choices(2).single().id)
    }

    private fun searchReady(
        rows: List<Triple<String, String, String>>,
        query: String? = null,
        search: Boolean = true,
        allApps: Boolean = true,
        offer: String = this.offer,
        page: Int = 0,
        pageCount: Int = 1,
        installed: Boolean = false,
    ): WindowPicker.Advertised {
        val choices = rows.joinToString(",") { (id, app, title) ->
            """{"id":"$id","app":${Json.write(app)},"title":${Json.write(title)},"kind":"window"}"""
        }
        val extra = buildString {
            if (search) append(""","search":1""")
            if (query != null) append(""","query":${Json.write(query)}""")
            if (allApps) append(""","allApps":1""")
            if (installed) append(",\"catalog\":\"installed\"")
        }
        val raw = Json.parseObject(
            """{"version":1,"state":"ready","offer":"$offer","page":$page,"pageCount":$pageCount$extra,"choices":[$choices]}""".toByteArray(),
        )
        return assertNotNull(WindowPicker.parse(raw))
    }

    private fun jsonReady(
        app: String,
        title: String,
        page: Int? = null,
        pageCount: Int? = null,
        appID: String? = null,
        kind: String? = null,
        detail: String? = null,
    ): Map<String, Any?>? {
        val pageFields = buildString {
            if (page != null) append(""","page":$page""")
            if (pageCount != null) append(""","pageCount":$pageCount""")
        }
        val markers = buildString {
            if (appID != null) append(""","appID":${Json.write(appID)}""")
            if (kind != null) append(""","kind":${Json.write(kind)}""")
            if (detail != null) append(""","detail":${Json.write(detail)}""")
        }
        return Json.parseObject(
            """{"version":1,"state":"ready","offer":"$offer"$pageFields,"choices":[{"id":"$first","app":${Json.write(app)},"title":${Json.write(title)}$markers}]}""".toByteArray(),
        )
    }

    private fun advertised(state: String) = WindowPicker.Advertised(
        when (state) {
            "pending" -> WindowPicker.Phase.PENDING
            "ready" -> WindowPicker.Phase.READY
            "denied" -> WindowPicker.Phase.DENIED
            else -> WindowPicker.Phase.AVAILABLE
        },
        null,
        emptyList(),
    )

    private fun group(choice: WindowPicker.Choice) = WindowPicker.AppGroup("name:${choice.app}", choice.app.ifEmpty { "Mac App" }, listOf(choice))

    private fun ready(offer: String = this.offer, id: String = first, page: Int = 0, pageCount: Int = 1) =
        WindowPicker.Advertised(
            WindowPicker.Phase.READY, offer, listOf(WindowPicker.Choice(id, "Claude", "Chat")), page, pageCount,
        )

    private fun list(
        picker: WindowPicker.Advertised? = null,
        active: Source = Source.None,
        launch: String? = "launch-1",
        locked: Boolean? = null,
        scoped: Boolean? = true,
    ) = WindowList(
        "Mac", emptyList(), active, launch, null, null, null, null,
        scopedWindow = scoped, locked = locked, windowPicker = picker,
    )
}
