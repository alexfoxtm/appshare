package sill.protocol

import java.io.ByteArrayOutputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutorService
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class ViewerModesTest {
    private val generation = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
    private val nextGeneration = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
    private val display = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
    private val otherDisplay = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
    private val scope = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee"
    private val available = parseList(
        ""","viewerModes":{"generation":"$generation","offered":["mirror","windows"],"active":"windows","note":"Ready"}""",
    )
    private val state = requireNotNull(available.viewerModes)

    @Test fun mirrorPreviewCatalogKeepsItsOfferWhenOnlyControlChanges() {
        val picture = "ffffffff-ffff-4fff-8fff-ffffffffffff"
        val picker = WindowPicker.Advertised(WindowPicker.Phase.READY, generation,
            listOf(WindowPicker.Choice(scope, "Notes", "Draft", kind = "window")), supportsPreviews = true)
        val mirror = ViewerModes.Mirror(listOf(ViewerModes.Display(display, "Main")), display, true,
            controlScope = scope, pictureScope = picture)
        val shown = available.copy(active = Source.Desktop, scopedWindow = true, windowPicker = picker,
            viewerModes = ViewerModes.State(generation, setOf("mirror"), "mirror", null, mirror))
        val chooser = WindowChoice()
        chooser.observe(shown, 1, true, "mac", mirrorGallery = true)
        val replacement = shown.copy(viewerModes = shown.viewerModes?.copy(generation = nextGeneration,
            mirror = mirror.copy(controlScope = null)))
        assertFalse(chooser.observe(replacement, 2, true, "mac", mirrorGallery = true))
        assertEquals(generation, chooser.offer(3))
        assertEquals(listOf(scope), chooser.choices(3).map { it.id })
    }

    @Test fun mirrorPreviewCatalogRetiresWhenItsPictureChangesOrLegacyOfferChanges() {
        val picker = WindowPicker.Advertised(WindowPicker.Phase.READY, generation,
            listOf(WindowPicker.Choice(scope, "Notes", "Draft", kind = "window")), supportsPreviews = true)
        for (picture in listOf(null, "ffffffff-ffff-4fff-8fff-ffffffffffff")) {
            val mirror = ViewerModes.Mirror(listOf(ViewerModes.Display(display, "Main")), display, true,
                controlScope = scope, pictureScope = picture)
            val shown = available.copy(active = Source.Desktop, scopedWindow = true, windowPicker = picker,
                viewerModes = ViewerModes.State(generation, setOf("mirror"), "mirror", null, mirror))
            val chooser = WindowChoice()
            chooser.observe(shown, 1, true, "mac", mirrorGallery = true)
            val replacement = shown.copy(viewerModes = shown.viewerModes?.copy(generation = nextGeneration,
                mirror = mirror.copy(pictureScope = picture?.let { nextGeneration })))
            assertTrue(chooser.observe(replacement, 2, true, "mac", mirrorGallery = true))
        }
    }

    @Test fun negotiatesAndSendsTheExactCurrentOffer() = withFixture { fixture ->
        assertEquals(1, Payloads.hello("1", "1", "Fixture", viewerModes = true)["viewerModes"])
        assertFalse("viewerModes" in Payloads.hello("1", "1", "Fixture"))
        assertFalse("mirrorAutomaticControl" in Payloads.hello("1", "1", "Fixture", viewerModes = true))
        assertFalse("mirrorAutomaticControl" in Payloads.hello("1", "1", "Fixture", mirrorAutomaticControl = true))
        assertEquals(1, Payloads.hello("1", "1", "Fixture", viewerModes = true,
            mirrorAutomaticControl = true)["mirrorAutomaticControl"])
        assertEquals(ViewerModes.State(generation, setOf("mirror", "windows"), "windows", "Ready"), state)
        fixture.publish(available)
        assertTrue(fixture.session.requestViewerMode("mirror", state))
        val packet = fixture.messages().single()
        assertEquals(216, packet.kind)
        assertTrue(packet.payload.size <= 256)
        assertEquals(mapOf("generation" to generation, "mode" to "mirror"), Json.parseObject(packet.payload))
    }

    @Test fun refusesMalformedOrRetiredOffersAndDropsQueuedRequests() {
        assertNull(parseList("").viewerModes)
        assertNull(parseList(""","viewerModes":{"generation":"${generation.uppercase()}","offered":["mirror"]}""").viewerModes)
        assertNull(parseList(""","viewerModes":{"generation":"$generation","offered":["mirror","extra"]}""").viewerModes)
        assertNotNull(parseList(""","viewerModes":{"generation":"$generation","offered":["terminal"]}""").viewerModes)
        withFixture(localNegotiated = false) { fixture ->
            fixture.publish(available)
            assertNull(fixture.session.windowList?.viewerModes)
            assertFalse(fixture.session.requestViewerMode("mirror", state))
        }
        withFixture { fixture ->
            val release = CountDownLatch(1)
            fixture.writer.execute { release.await(5, TimeUnit.SECONDS) }
            val session = fixture.session
            try {
                fixture.publish(available)
                assertFalse(session.requestViewerMode("terminal", state))
                assertTrue(session.requestViewerMode("mirror", state))
                val next = available.copy(viewerModes = state.copy(generation = nextGeneration))
                fixture.publish(next)
                assertFalse(session.requestViewerMode("mirror", state))
                fixture.publish(available)
                assertTrue(session.requestViewerMode("mirror", state))
                fixture.publish(available.copy(locked = true, viewerModes = null))
                assertFalse(session.requestViewerMode("mirror", state))
                fixture.publish(available)
                assertTrue(session.requestViewerMode("mirror", state))
                session.setViewerModeForeground(false)
                assertFalse(session.requestViewerMode("mirror", state))
                session.setViewerModeForeground(true)
                assertTrue(session.requestViewerMode("mirror", state))
                session.setBackgroundPaused(true)
                assertFalse(session.requestViewerMode("mirror", state))
                session.setBackgroundPaused(false)
            } finally {
                release.countDown()
            }
            assertTrue(fixture.messages().isEmpty())

            val stopRelease = CountDownLatch(1)
            fixture.writer.execute { stopRelease.await(5, TimeUnit.SECONDS) }
            try {
                assertTrue(session.requestViewerMode("mirror", state))
                session.close()
                assertFalse(session.requestViewerMode("mirror", state))
            } finally {
                stopRelease.countDown()
            }
            assertTrue(fixture.writer.awaitTermination(5, TimeUnit.SECONDS))
            assertTrue(fixture.output.size() == 0)
        }
    }

    @Test fun scopedMirrorAdmitsPicturesAndReadOnlyGalleryForTheCurrentGeneration() {
        val offer = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
        val id = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
        val request = WindowPicker.requestBody(previews = true)
        val page = assertNotNull(WindowPicker.requestPageBody(1, offer))
        val query = assertNotNull(WindowPicker.requestQueryBody(offer, "Notes"))
        val cancel = WindowPicker.cancelPreviewsBody()
        val choose = assertNotNull(WindowPicker.chooseBody(offer, id))
        val preview = (offer + id).toByteArray() + byteArrayOf(0xff.toByte(), 0xd8.toByte())
        val picker = """{"version":1,"state":"ready","offer":"$offer","pageCount":2,"previews":1,"search":1,
            "choices":[{"id":"$id","app":"Notes","title":"Draft","kind":"window"}]}"""
        fun publish(fixture: Fixture, mode: String = "mirror", token: String? = generation, locked: Boolean = false): WindowList {
            val modes = token?.let { ""","viewerModes":{"generation":"$it","offered":["mirror","windows"],"active":"$mode"}""" }.orEmpty()
            fixture.receive(Kind.WINDOW_LIST, """{"active":{"desktop":{}},"launchID":"fixture","scopedWindow":true,
                "locked":$locked,"windowPicker":$picker$modes}""".toByteArray())
            return assertNotNull(fixture.session.windowList)
        }
        fun media(fixture: Fixture) {
            fixture.receive(Kind.PARAMETER_SETS, byteArrayOf(4, 1, 0, 2, 0x42, 1))
            fixture.receive(Kind.FRAME, byteArrayOf(1))
            fixture.receive(Kind.PICKER_PREVIEW, preview)
        }

        withFixture { fixture ->
            val session = fixture.session
            val mirror = publish(fixture)
            assertTrue(session.admitsViewerMirror(mirror))
            assertFalse(session.admitsViewerMirror(mirror.copy()))
            assertFalse(WindowPicker.canSend(mirror))
            assertTrue(WindowPicker.canSend(mirror, mirrorGallery = true))
            val chooser = WindowChoice()
            chooser.observe(mirror, 1, true, "mac", mirrorGallery = session.admitsViewerMirror(mirror))
            assertEquals(listOf(id), chooser.choices(2).map { it.id })
            assertNull(chooser.choose(id, 2))
            assertTrue(session.sendWindowPicker(request))
            assertTrue(session.sendWindowPicker(page))
            assertTrue(session.sendWindowPicker(query))
            assertTrue(session.sendWindowPicker(cancel))
            assertFalse(session.sendWindowPicker(choose))
            assertFalse(session.sendWindowPicker(assertNotNull(WindowPicker.requestPageBody(1, generation))))
            media(fixture)
            val expectedMedia = listOf(Kind.PARAMETER_SETS, Kind.FRAME, Kind.PICKER_PREVIEW)
            assertEquals(expectedMedia, fixture.received)
            assertEquals(listOf("request", "request", "request", "cancelPreviews"),
                fixture.messages().map { WindowPicker.readCommand(it.payload) })

            val release = CountDownLatch(1)
            fixture.writer.execute { release.await(5, TimeUnit.SECONDS) }
            try {
                assertTrue(session.sendWindowPicker(page))
                val replacement = publish(fixture, token = nextGeneration)
                assertFalse(session.admitsViewerMirror(mirror))
                assertTrue(session.admitsViewerMirror(replacement))
                assertTrue(chooser.observe(replacement, 3, true, "mac", mirrorGallery = true))
                assertNull(chooser.choose(id, 4))
            } finally {
                release.countDown()
            }
            assertEquals(4, fixture.messages().size)

            assertFalse(session.admitsViewerMirror(publish(fixture, mode = "windows")))
            media(fixture)
            assertFalse(session.admitsViewerMirror(publish(fixture, locked = true)))
            media(fixture)
            assertFalse(session.admitsViewerMirror(publish(fixture, token = generation.uppercase())))
            media(fixture)
            assertFalse(session.admitsViewerMirror(publish(fixture, token = null)))
            assertFalse(session.sendWindowPicker(request))
            media(fixture)
            val beforeStop = publish(fixture)
            session.close()
            assertFalse(session.admitsViewerMirror(beforeStop))
            media(fixture)
            assertEquals(expectedMedia, fixture.received)
        }

        withFixture(localNegotiated = false) { fixture ->
            assertFalse(fixture.session.admitsViewerMirror(publish(fixture)))
            assertFalse(fixture.session.sendWindowPicker(request))
            media(fixture)
            assertTrue(fixture.received.isEmpty())
        }
    }

    @Test fun focusesOnlyTheOfferedWindowUnderTheRenderedControlGrant() = withFixture { fixture ->
        val offer = "55555555-5555-4555-8555-555555555555"
        val choice = "66666666-6666-4666-8666-666666666666"
        val picker = assertNotNull(WindowPicker.parse(mapOf("version" to 1L, "state" to "ready",
            "offer" to offer, "mirrorFocus" to 1L, "choices" to listOf(mapOf("id" to choice,
                "app" to "Notes", "title" to "Fixture", "kind" to "window", "mirrorFocusable" to true)))))
        assertTrue(picker.supportsMirrorFocus)
        assertEquals(true, picker.choices.single().mirrorFocusable)
        val selected = picker.choices.single()
        val list = mirrorList(scope).copy(windowPicker = picker.copy(choices = emptyList()))
        fixture.publish(list)
        val state = assertNotNull(list.viewerModes)
        assertTrue(fixture.session.focusViewerMirrorWindow(state, offer, selected) { true })
        val sent = fixture.messages().single()
        assertEquals(Kind.GESTURE, sent.kind)
        assertEquals(mapOf("gesture" to "focusMirrorWindow", "pickerOffer" to offer,
            "pickerChoice" to choice, "scopedWindowSwitch" to scope), Json.parseObject(sent.payload))
        assertFalse(fixture.session.focusViewerMirrorWindow(state, offer, selected) { false })
        assertFalse(fixture.session.focusViewerMirrorWindow(state, offer, selected.copy(id = generation, mirrorFocusable = false)) { true })
        fixture.publish(list.copy(windowPicker = list.windowPicker?.copy(supportsMirrorFocus = false)))
        assertFalse(fixture.session.focusViewerMirrorWindow(state, offer, selected) { true })
    }

    @Test fun retiresQueuedMirrorFocusWhenItsCatalogOrControlChanges() = withFixture { fixture ->
        val offer = "55555555-5555-4555-8555-555555555555"
        val choice = "66666666-6666-4666-8666-666666666666"
        val picker = WindowPicker.Advertised(WindowPicker.Phase.READY, offer,
            listOf(WindowPicker.Choice(choice, "Notes", "Fixture", kind = "window", mirrorFocusable = true)),
            supportsMirrorFocus = true)
        val selected = picker.choices.single()
        val list = mirrorList(scope).copy(windowPicker = picker)
        val state = assertNotNull(list.viewerModes)
        fixture.publish(list)
        fixture.withWriterBlocked {
            assertTrue(fixture.session.focusViewerMirrorWindow(state, offer, selected) { true })
            fixture.publish(list.copy(windowPicker = picker.copy(offer = nextGeneration)))
        }
        assertTrue(fixture.messages().isEmpty())
        fixture.publish(list.copy(windowPicker = picker.copy(choices = picker.choices.map {
            it.copy(mirrorFocusable = false)
        })))
        assertFalse(fixture.session.focusViewerMirrorWindow(state, offer, selected.copy(mirrorFocusable = false)) { true })
        fixture.publish(list)
        fixture.withWriterBlocked {
            assertTrue(fixture.session.focusViewerMirrorWindow(state, offer, selected) { true })
            fixture.publish(mirrorList())
        }
        assertTrue(fixture.messages().isEmpty())
    }

    @Test fun requestsMirrorOptionsAndSendsOnlyAcknowledgedScopedInput() = withFixture { fixture ->
        val session = fixture.session
        val ready = mirrorList()
        fixture.publish(ready)
        val offer = assertNotNull(ready.viewerModes)
        assertEquals(ViewerModes.Mirror(listOf(ViewerModes.Display(display, "Main"),
            ViewerModes.Display(otherDisplay, "Virtual")), display, true, null), offer.mirror)
        val events = listOf(
            Input.pointer(PointerAction.LEFT_DOWN, 0.25, 0.5),
            Input.pointer(PointerAction.LEFT_UP, 0.25, 0.5),
            Input.scrollGesture(ScrollPhase.BEGAN, 0.25, 0.5),
            Input.scroll(0.25, 0.5, 0.0, -0.75),
            Input.scrollGesture(ScrollPhase.ENDED, 0.25, 0.5),
            Input.key(4, true, Modifiers.SHIFT), Input.key(4, false, Modifiers.SHIFT),
            Input.text("hello"),
        )
        assertFalse(session.sendViewerMirrorInput(offer, events) { true })
        assertTrue(session.requestViewerMode("mirror", offer, display = otherDisplay, control = true))
        val request = fixture.messages().single()
        assertEquals(Kind.VIEWER_MODE, request.kind)
        assertTrue(request.payload.size <= 256)
        assertEquals(mapOf("generation" to generation, "mode" to "mirror", "display" to otherDisplay, "control" to true),
            Json.parseObject(request.payload))

        val granted = mirrorList(scope, selected = otherDisplay, token = nextGeneration)
        fixture.publish(granted)
        val grant = assertNotNull(granted.viewerModes)
        events.forEach { session.input(it) }
        assertTrue(session.sendViewerMirrorInput(grant, events) { true })
        val sent = fixture.messages().drop(1)
        assertEquals(List(events.size) { Kind.INPUT }, sent.map { it.kind })
        assertEquals(events.map { Json.parseObject(Json.bytes(it + ("scopedWindowSwitch" to scope))) },
            sent.map { Json.parseObject(it.payload) })
        assertTrue(session.requestViewerMode("mirror", grant, control = false))
        val stop = fixture.messages().last()
        assertEquals(Kind.VIEWER_MODE, stop.kind)
        assertEquals(mapOf("generation" to nextGeneration, "mode" to "mirror", "control" to false),
            Json.parseObject(stop.payload))
    }

    @Test fun rejectsMalformedAndRetiredMirrorControlAtSendAndWrite() = withFixture { fixture ->
        val session = fixture.session
        val granted = mirrorList(scope)
        val expected = assertNotNull(granted.viewerModes)
        val click = Input.pointer(PointerAction.LEFT_UP, 0.25, 0.5)
        val events = listOf(click)
        fixture.publish(granted)
        assertFalse(session.requestViewerMode("windows", expected, control = true))
        assertFalse(session.requestViewerMode("mirror", expected, display = nextGeneration))
        assertFalse(session.sendViewerMirrorInput(expected, listOf(click + ("scopedWindowSwitch" to scope))) { true })
        assertFalse(session.sendViewerMirrorInput(expected, listOf(Input.pointer(PointerAction.MOVE, Double.NaN, 0.5))) { true })
        assertFalse(session.sendViewerMirrorInput(expected, listOf(mapOf("space" to mapOf("_0" to "left")))) { true })
        assertFalse(session.sendViewerMirrorInput(expected, events) { false })

        val invalid = listOf(
            mirrorList(scope.uppercase()),
            mirrorList(scope, canControl = false),
            mirrorList(scope, selected = "00000000-0000-0000-0000-000000000000"),
            mirrorList(generation),
            mirrorList(otherDisplay),
            granted.copy(viewerModes = expected.copy(mirror = null)),
        )
        for (list in invalid) {
            fixture.publish(list)
            val offer = assertNotNull(session.windowList?.viewerModes)
            assertNull(offer.mirror)
            assertTrue(session.admitsViewerMirror(session.windowList))
            assertFalse(session.requestViewerMode("mirror", offer, control = true))
            assertFalse(session.sendViewerMirrorInput(offer, events) { true })
        }

        val retired = listOf(
            mirrorList(),
            mirrorList(nextGeneration),
            mirrorList(scope, selected = otherDisplay),
            mirrorList(scope, token = nextGeneration),
            granted.copy(locked = true),
            granted.copy(offConsole = true),
        )
        fixture.publish(granted)
        fixture.withWriterBlocked {
            for (replacement in retired) {
                assertTrue(session.sendViewerMirrorInput(expected, events) { true })
                fixture.publish(replacement)
                assertFalse(session.sendViewerMirrorInput(expected, events) { true })
                fixture.publish(granted)
            }
            assertTrue(session.sendViewerMirrorInput(expected, events) { true })
            session.setViewerModeForeground(false)
            assertFalse(session.sendViewerMirrorInput(expected, events) { true })
            session.setViewerModeForeground(true)
            val rendered = AtomicBoolean(true)
            assertTrue(session.sendViewerMirrorInput(expected, events, rendered::get))
            rendered.set(false)
        }
        val release = fixture.messages().single()
        assertEquals(Kind.VIEWER_MODE, release.kind)
        assertEquals(mapOf("generation" to generation, "mode" to "mirror", "display" to display, "control" to false),
            Json.parseObject(release.payload))
        fixture.output.reset()

        fixture.withWriterBlocked {
            assertTrue(session.sendViewerMirrorInput(expected, events) { true })
            session.close()
            assertFalse(session.sendViewerMirrorInput(expected, events) { true })
        }
        assertTrue(fixture.writer.awaitTermination(5, TimeUnit.SECONDS))
        assertEquals(0, fixture.output.size())
    }

    @Test fun pauseWithoutStopRetiresLateGrantsAndDiscardsReleasesForSupersededOffers() = withFixture { fixture ->
        val session = fixture.session
        fixture.publish(mirrorList())
        session.setViewerModeForeground(false)
        assertTrue(fixture.messages().isEmpty())
        fixture.withWriterBlocked {
            fixture.publish(mirrorList(scope))
            fixture.publish(mirrorList())
            fixture.publish(mirrorList(scope, selected = otherDisplay, token = nextGeneration))
        }
        val release = fixture.messages().single()
        assertEquals(Kind.VIEWER_MODE, release.kind)
        assertEquals(mapOf("generation" to nextGeneration, "mode" to "mirror", "display" to otherDisplay, "control" to false),
            Json.parseObject(release.payload))
    }

    @Test fun automaticDisplaySelectionAndForegroundRearmUseFreshGrants() = withFixture { fixture ->
        val session = fixture.session
        val first = mirrorList(scope, automaticControl = true)
        val second = mirrorList(nextGeneration, selected = otherDisplay, automaticControl = true)
        val ready = mirrorList(selected = otherDisplay, automaticControl = true)
        val renewed = mirrorList("ffffffff-ffff-4fff-8fff-ffffffffffff", selected = otherDisplay,
            token = nextGeneration, automaticControl = true)
        val firstState = assertNotNull(first.viewerModes)
        val secondState = assertNotNull(second.viewerModes)
        val events = listOf(Input.pointer(PointerAction.MOVE, 0.25, 0.5))

        assertTrue(firstState.mirror?.automaticControl == true)
        fixture.publish(first)
        assertTrue(session.requestViewerMode("mirror", firstState, display = otherDisplay))
        assertEquals(mapOf("generation" to generation, "mode" to "mirror", "display" to otherDisplay),
            Json.parseObject(fixture.messages().single().payload))
        fixture.publish(second)
        assertTrue(session.admitsViewerMirrorControl(second))
        fixture.withWriterBlocked {
            assertTrue(session.sendViewerMirrorInput(secondState, events) { true })
            session.setViewerModeForeground(false)
            session.setViewerModeForeground(true)
            assertFalse(session.admitsViewerMirrorControl(second))
            assertFalse(session.sendViewerMirrorInput(secondState, events) { true })
        }
        assertEquals(mapOf("generation" to generation, "mode" to "mirror", "display" to otherDisplay, "control" to false),
            Json.parseObject(fixture.messages().drop(1).single().payload))
        fixture.publish(ready)
        assertTrue(session.requestViewerMode("mirror", assertNotNull(ready.viewerModes), display = otherDisplay, control = true))
        assertEquals(true, Json.parseObject(fixture.messages().last().payload)?.get("control"))
        fixture.publish(renewed)
        assertTrue(session.sendViewerMirrorInput(assertNotNull(renewed.viewerModes), events) { true })
        assertEquals(Kind.INPUT, fixture.messages().last().kind)
    }

    @Test fun selectsAnAdvertisedSpaceWithTheExactRevisionAndRenderedGrant() = withFixture { fixture ->
        val lastSpace = "18446744073709551615"
        val spaces = """{"revision":"$nextGeneration","current":"2","ids":["2","$lastSpace"]}"""
        val list = mirrorList(scope, spaces = spaces)
        val expected = assertNotNull(list.viewerModes)
        fixture.publish(list)
        assertEquals(ViewerModes.Spaces(nextGeneration, "2", listOf("2", lastSpace)), expected.mirror?.spaces)
        assertFalse(fixture.session.selectViewerMirrorSpace(expected, "2") { true })
        assertFalse(fixture.session.selectViewerMirrorSpace(expected, "3") { true })
        assertFalse(fixture.session.selectViewerMirrorSpace(expected, lastSpace) { false })
        assertTrue(fixture.session.selectViewerMirrorSpace(expected, lastSpace) { true })
        val request = fixture.messages().single()
        assertEquals(Kind.GESTURE, request.kind)
        assertEquals(mapOf("gesture" to "selectSpace", "space" to lastSpace, "spaceRevision" to nextGeneration,
            "scopedWindowSwitch" to scope), Json.parseObject(request.payload))

        fixture.withWriterBlocked {
            assertTrue(fixture.session.selectViewerMirrorSpace(expected, lastSpace) { true })
            fixture.publish(mirrorList(scope, spaces = spaces.replace(nextGeneration, otherDisplay)))
            assertFalse(fixture.session.selectViewerMirrorSpace(expected, lastSpace) { true })
        }
        assertEquals(1, fixture.messages().size)
    }

    @Test fun selectsOnlyTheCurrentWorkspaceCatalogUnderTheRenderedGrant() = withFixture { fixture ->
        val workspaces = ViewerModes.Workspaces(nextGeneration, listOf(
            ViewerModes.WorkspaceDisplay(display, "1", listOf("1", "2")),
            ViewerModes.WorkspaceDisplay(otherDisplay, "3", listOf("3", "4"))))
        val raw = """{"generation":"$generation","offered":["mirror"],"active":"mirror",
            "mirror":{"display":"$display","canControl":true,"controlScope":"$scope",
            "displays":[{"id":"$display","name":"Main"},{"id":"$otherDisplay","name":"Other"}],
            "workspaces":{"revision":"$nextGeneration","displays":[
            {"display":"$display","current":"1","ids":["1","2"]},
            {"display":"$otherDisplay","current":"3","ids":["3","4"]}]}}}"""
        val parsed = assertNotNull(ViewerModes.parse(Json.parseObject(raw.toByteArray())))
        assertEquals(workspaces, parsed.mirror?.workspaces)
        val list = mirrorList(scope).copy(viewerModes = parsed)
        fixture.publish(list)
        assertFalse(fixture.session.selectViewerMirrorWorkspace(parsed, display, "1", nextGeneration) { true })
        assertFalse(fixture.session.selectViewerMirrorWorkspace(parsed, otherDisplay, "4", generation) { true })
        assertFalse(fixture.session.selectViewerMirrorWorkspace(parsed, otherDisplay, "4", nextGeneration) { false })
        assertTrue(fixture.session.selectViewerMirrorWorkspace(parsed, otherDisplay, "4", nextGeneration) { true })
        assertEquals(mapOf("gesture" to "selectWorkspace", "workspaceDisplay" to otherDisplay, "space" to "4",
            "spaceRevision" to nextGeneration, "scopedWindowSwitch" to scope), Json.parseObject(fixture.messages().single().payload))
        fixture.withWriterBlocked {
            assertTrue(fixture.session.selectViewerMirrorWorkspace(parsed, otherDisplay, "4", nextGeneration) { true })
            fixture.publish(list.copy(viewerModes = parsed.copy(mirror = parsed.mirror?.copy(workspaces = workspaces.copy(revision = generation)))))
        }
        assertEquals(1, fixture.messages().size)
    }

    @Test fun invalidOrMissingSpacesCannotSelectAndLeaveMirrorAvailable() = withFixture { fixture ->
        fun spaces(current: String, ids: String, revision: String = nextGeneration) =
            """{"revision":"$revision","current":"$current","ids":$ids}"""
        val invalid = listOf(null, spaces("2", """["1","1"]"""), spaces("1", """["1","1"]"""),
            spaces("0", """["0"]"""), spaces("01", """["01"]"""), spaces("1", """[1]"""),
            spaces("18446744073709551616", """["18446744073709551616"]"""),
            spaces("1", (1..33).joinToString(prefix = "[", postfix = "]") { "\"$it\"" }),
            spaces("1", """["1"]""", nextGeneration.uppercase()))
        for (value in invalid) {
            val list = mirrorList(scope, spaces = value)
            fixture.publish(list)
            val expected = assertNotNull(list.viewerModes)
            val mirror = assertNotNull(expected.mirror)
            assertNull(mirror.spaces)
            assertTrue(fixture.session.admitsViewerMirror(fixture.session.windowList))
            assertFalse(fixture.session.selectViewerMirrorSpace(expected, "1") { true })
        }
        assertTrue(fixture.messages().isEmpty())
    }

    @Test fun missionControlHoldAllowsOnlyScopedOverviewRecoveryAndStopControl() = withFixture { fixture ->
        val events = listOf(Input.key(4, true, 0))
        val active = mirrorList(scope)
        val paused = mirrorList(scope, inputPaused = true)
        val expected = assertNotNull(active.viewerModes)
        val hold = assertNotNull(paused.viewerModes)
        assertTrue(hold.mirror?.inputPaused == true)
        fixture.publish(active)
        assertFalse(fixture.session.closeViewerMirrorOverview(expected) { true })
        fixture.withWriterBlocked {
            assertTrue(fixture.session.sendViewerMirrorInput(expected, events) { true })
            fixture.publish(paused)
            assertFalse(fixture.session.sendViewerMirrorInput(hold, events) { true })
            assertFalse(fixture.session.closeViewerMirrorOverview(hold) { false })
            assertTrue(fixture.session.closeViewerMirrorOverview(hold) { true })
            assertTrue(fixture.session.requestViewerMode("mirror", hold, control = false))
        }
        val messages = fixture.messages()
        assertEquals(listOf(Kind.GESTURE, Kind.VIEWER_MODE), messages.map { it.kind })
        assertEquals(mapOf("gesture" to "closeSpaceOverview", "scopedWindowSwitch" to scope),
            Json.parseObject(messages.first().payload))
        fixture.withWriterBlocked {
            assertTrue(fixture.session.closeViewerMirrorOverview(hold) { true })
            fixture.publish(active)
        }
        assertEquals(2, fixture.messages().size)
    }

    @Test fun mirrorAudioListenStartsExplicitlyAndCannotFollowAnotherDisplay() = withFixture { fixture ->
        val offer = mirrorList().copy(scopedAudio = scope)
        fixture.publish(offer)
        assertTrue(fixture.messages().isEmpty())
        fixture.withWriterBlocked {
            assertTrue(fixture.session.listenForScopedAudio(scope, nextGeneration, enabled = true))
            fixture.publish(mirrorList(selected = otherDisplay).copy(scopedAudio = scope))
        }
        assertTrue(fixture.messages().isEmpty())
        assertTrue(fixture.session.listenForScopedAudio(scope, nextGeneration, enabled = true))
        val listen = fixture.messages().single()
        assertEquals(Kind.SCOPED_AUDIO_LISTEN, listen.kind)
        assertEquals(mapOf("grant" to scope, "listen" to true, "subscription" to nextGeneration),
            Json.parseObject(listen.payload))
    }

    @Test fun displayRoleMustBeAStringWhenPresentAndIsNullWhenOmitted() {
        fun mirror(role: String): WindowList = requireNotNull(WindowList.parse("""
            {"windows":[],"active":{"desktop":{}},"launchID":"fixture","scopedWindow":true,
            "viewerModes":{"generation":"$generation","offered":["mirror"],"active":"mirror","mirror":{
            "displays":[{"id":"$display","name":"Main"$role}],"display":"$display","canControl":false}}}
        """.trimIndent().toByteArray()))

        assertNull(mirror(""","role":null""").viewerModes?.mirror)
        val omitted = mirror("").viewerModes?.mirror?.displays?.single()
        assertEquals(display, omitted?.id)
        assertNull(omitted?.role)
    }

    private fun mirrorList(
        grant: String? = null,
        selected: String = display,
        token: String = generation,
        canControl: Boolean = true,
        spaces: String? = null,
        inputPaused: Boolean? = null,
        automaticControl: Boolean? = null,
    ): WindowList {
        val scopeField = grant?.let { ",\"controlScope\":\"$it\"" }.orEmpty()
        val spacesField = spaces?.let { ",\"spaces\":$it" }.orEmpty()
        val pausedField = inputPaused?.let { ",\"inputPaused\":$it" }.orEmpty()
        val automaticField = automaticControl?.let { ",\"automaticControl\":$it" }.orEmpty()
        return requireNotNull(WindowList.parse("""
            {"windows":[],"active":{"desktop":{}},"launchID":"fixture","scopedWindow":true,
            "viewerModes":{"generation":"$token","offered":["mirror","windows"],"active":"mirror","mirror":{
            "displays":[{"id":"$display","name":"Main"},{"id":"$otherDisplay","name":"Virtual"}],
            "display":"$selected","canControl":$canControl$scopeField$spacesField$pausedField$automaticField}}}
        """.trimIndent().toByteArray()))
    }

    private fun parseList(extra: String): WindowList = requireNotNull(
        WindowList.parse("""{"windows":[],"active":{"none":{}},"launchID":"fixture"$extra}""".toByteArray()),
    )

    private fun withFixture(localNegotiated: Boolean = true, test: (Fixture) -> Unit) {
        val fixture = Fixture(localNegotiated)
        try {
            test(fixture)
        } finally {
            fixture.session.close()
        }
    }

    private class Fixture(localNegotiated: Boolean) {
        val received = mutableListOf<Int>()
        val session = Session(Target("fixture.local", 1, ByteArray(32)), DeviceIdentity.generate(),
            "Fixture", "1", "1", object : SessionListener {
                override fun onParameterSets(sets: ParameterSets) { received.add(Kind.PARAMETER_SETS) }
                override fun onFrame(payload: ByteArray, keyframe: Boolean, hostTimestamp: Double) { received.add(Kind.FRAME) }
                override fun onPickerPreview(shot: PickerPreviews.Shot) { received.add(Kind.PICKER_PREVIEW) }
            }, scopedAudio = true).apply { autoDesktop = false }
        val output = ByteArrayOutputStream()
        val writer = field("writer").get(session) as ExecutorService
        private val receive = Session::class.java.getDeclaredMethod("onWindowList", WindowList::class.java)
            .apply { isAccessible = true }
        private val handle = Session::class.java.getDeclaredMethod("handle", Message::class.java)
            .apply { isAccessible = true }

        init {
            field("supportsViewerModes").setBoolean(session, localNegotiated)
            field("out").set(session, output)
        }

        fun publish(list: WindowList) {
            receive.invoke(session, list)
        }

        fun receive(kind: Int, payload: ByteArray) {
            handle.invoke(session, Message(kind, Wire.now(), false, payload))
        }

        fun withWriterBlocked(test: () -> Unit) {
            val release = CountDownLatch(1)
            writer.execute { release.await(5, TimeUnit.SECONDS) }
            try {
                test()
            } finally {
                release.countDown()
            }
        }

        fun messages(): List<Message> {
            writer.submit {}.get(5, TimeUnit.SECONDS)
            val reader = MessageReader(output.toByteArray().inputStream())
            return generateSequence(reader::next).toList()
        }

        private fun field(name: String) = Session::class.java.getDeclaredField(name).apply { isAccessible = true }
    }
}
