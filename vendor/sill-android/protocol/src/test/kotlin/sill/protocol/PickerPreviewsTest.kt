package sill.protocol

import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class PickerPreviewsTest {
    private val offer = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
    private val first = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
    private val later = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
    private val jpeg = byteArrayOf(0xff.toByte(), 0xd8.toByte(), 0xff.toByte())

    @Test fun freshRunningOptsInAndEarlyImageWaitsForItsMatchingPage() {
        val choice = WindowChoice()
        val list = WindowList.parse("""{"macName":"Fixture","windows":[],"active":{"none":{}},
            "scopedWindow":true,"windowPicker":{"version":1,"state":"available","previews":1,"allApps":1}}""".toByteArray())
        choice.observe(assertNotNull(list), now = 1, isPaired = true, id = "mac")
        assertEquals(true, Json.parseObject(assertNotNull(choice.request(2, previews = true)))?.get("previews"))
        assertFalse("previews" in assertNotNull(Json.parseObject(assertNotNull(WindowPicker.requestPageBody(1, offer)))))
        assertFalse("previews" in assertNotNull(Json.parseObject(assertNotNull(WindowPicker.requestQueryBody(offer, "Notes")))))
        assertFalse("previews" in assertNotNull(Json.parseObject(WindowPicker.requestBody(allApps = true, previews = true))))
        assertEquals("cancelPreviews", WindowPicker.readCommand(WindowPicker.cancelPreviewsBody()))

        val active = WindowPicker.Choice(first, "Notes", "Draft", kind = WindowPicker.WINDOW_KIND)
        val other = active.copy(id = later, app = "Mail", title = "Inbox")
        val previews = PickerPreviews.Catalog(offer)
        previews.observePage(0, 2, "", listOf(active))
        assertTrue(previews.cardsFor(listOf(active), includeLoading = true).getValue(first).loading)
        assertTrue(previews.cardsFor(listOf(active)).isEmpty())
        val firstShot = assertNotNull(PickerPreviews.parse((offer + first).toByteArray() + jpeg))
        assertTrue(previews.receive(firstShot))
        assertFalse(previews.cardsFor(listOf(active), includeLoading = true).getValue(first).loading)
        val early = assertNotNull(PickerPreviews.parse((offer + later).toByteArray() + jpeg))
        assertFalse(previews.receive(early))
        assertEquals(setOf(first), previews.cardsFor(listOf(active, other)).keys)
        previews.observePage(1, 2, "", listOf(other))
        assertContentEquals(jpeg, previews.cardsFor(listOf(other))[later]?.jpeg)
    }

    @Test fun unnegotiatedMalformedAndIneligiblePreviewsRemainPlaceholders() {
        val list = WindowList.parse("""{"macName":"Fixture","windows":[],"active":{"none":{}},
            "scopedWindow":true,"windowPicker":{"version":1,"state":"available","previews":true}}""".toByteArray())
        val choice = WindowChoice()
        choice.observe(assertNotNull(list), now = 1, isPaired = true, id = "mac")
        assertFalse("previews" in assertNotNull(Json.parseObject(assertNotNull(choice.request(2, previews = true)))))
        assertNull(WindowPicker.readCommand(WindowPicker.cancelPreviewsBody(), supportsPreviews = false))
        assertNull(WindowPicker.readCommand("""{"action":"request","previews":true,"offer":"$offer","page":1}""".toByteArray()))
        assertNull(PickerPreviews.parse((offer.uppercase() + first).toByteArray() + jpeg))
        assertNull(PickerPreviews.parse((offer + first).toByteArray() + byteArrayOf(0, 0)))
        assertNull(PickerPreviews.parse(((offer + first).toByteArray() + jpeg).copyOf(PickerPreviews.MAX_BYTES + 1)))

        val minimized = WindowPicker.Choice(first, "Notes", "Draft", kind = WindowPicker.WINDOW_KIND, detail = "Minimized")
        val visible = minimized.copy(id = later, title = "Project", detail = null)
        val previews = PickerPreviews.Catalog(offer)
        previews.observePage(0, 1, "", listOf(minimized, visible))
        assertFalse(previews.receive(PickerPreviews.Shot(offer, first, jpeg)))
        assertFalse(previews.receive(PickerPreviews.Shot(first, later, jpeg)))
        assertTrue(previews.cardsFor(listOf(minimized, visible)).isEmpty())
        assertEquals(visible, PickerPreviews.representative(WindowPicker.groups(listOf(minimized, visible)).single()))
        assertEquals(minimized, PickerPreviews.representative(WindowPicker.groups(listOf(minimized)).single()))
    }

    @Test fun previewCardStaysOnTheFirstOnScreenWindow() {
        val minimized = WindowPicker.Choice(first, "Notes", "Draft", kind = WindowPicker.WINDOW_KIND, detail = "Minimized")
        val visible = minimized.copy(id = later, title = "Project", detail = null)
        val laterWindow = visible.copy(id = "dddddddd-dddd-4ddd-8ddd-dddddddddddd", title = "Other")
        val group = WindowPicker.groups(listOf(minimized, visible, laterWindow)).single()
        assertEquals(visible, PickerPreviews.cardTarget(group))
        assertNull(PickerPreviews.cardTarget(WindowPicker.groups(listOf(minimized)).single()))
    }

    @Test fun negotiatedPreviewsKeepExactChoicesInGroupAndSourceOrder() {
        val unrelated = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
        val minimized = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee"
        val otherProcess = "ffffffff-ffff-4fff-8fff-ffffffffffff"
        val bundle = "com.example.Notes"
        val choice = WindowChoice()
        fun observe(picker: String, now: Long) {
            val list = WindowList.parse("""{"macName":"Fixture","windows":[],"active":{"none":{}},
                "scopedWindow":true,"windowPicker":$picker}""".toByteArray())
            choice.observe(assertNotNull(list), now = now, isPaired = true, id = "mac")
        }
        observe("""{"version":1,"state":"available","previews":1,"windowPreviews":1}""", 1)
        val request = assertNotNull(choice.request(2, previews = true))
        assertEquals(true, Json.parseObject(request)?.get("windowPreviews"))
        assertEquals("request", WindowPicker.readCommand(request, supportsPreviews = true, supportsWindowPreviews = true))
        assertTrue(choice.supportsWindowPreviews)
        observe("""{"version":1,"state":"ready","previews":1,"windowPreviews":1,"offer":"$offer",
            "choices":[
                {"id":"$first","app":"Notes","title":"Draft","appID":"1","kind":"window","bundleID":"$bundle"},
                {"id":"$unrelated","app":"Mail","title":"Inbox","kind":"window"},
                {"id":"$later","app":"Notes","title":"Draft","appID":"1","kind":"window","bundleID":"$bundle"},
                {"id":"$minimized","app":"Notes","title":"Archived","appID":"1","kind":"window","detail":"Minimized"},
                {"id":"$otherProcess","app":"Notes","title":"Separate process","appID":"2","kind":"window","bundleID":"$bundle"}
            ]}""", 3)
        val choices = choice.choices(4)
        val groups = WindowPicker.groups(choices)
        assertEquals(listOf(listOf(unrelated), listOf(first, later, minimized), listOf(otherProcess)),
            groups.map { group -> group.windows.map(WindowPicker.Choice::id) })
        assertNull(RecentSharedApp.suggested(groups, bundle))

        val previews = PickerPreviews.Catalog(offer, windowPreviews = true)
        val legacy = PickerPreviews.Catalog(offer)
        for (catalog in listOf(previews, legacy)) {
            catalog.observePage(0, 1, "", choices)
            assertTrue(catalog.receive(PickerPreviews.Shot(offer, later, jpeg)))
        }
        assertEquals(listOf(later), previews.cardsFor(choices).keys.toList())
        assertTrue(legacy.cardsFor(choices).isEmpty())
        for (catalog in listOf(previews, legacy)) {
            for (id in listOf(otherProcess, first, unrelated)) {
                assertTrue(catalog.receive(PickerPreviews.Shot(offer, id, jpeg)))
            }
            assertFalse(catalog.receive(PickerPreviews.Shot(offer, minimized, jpeg)))
        }
        assertEquals(listOf(unrelated, first, later, otherProcess), previews.cardsFor(choices).keys.toList())
        assertEquals(listOf(unrelated, first, otherProcess), legacy.cardsFor(choices).keys.toList())
        val picked = assertNotNull(choice.choose(later, 5))
        assertEquals(mapOf("action" to "choose", "offer" to offer, "id" to later), Json.parseObject(picked))
    }

    @Test fun windowPreviewsRequireAValidAdvertisementAndAFreshRunningPreviewRequest() {
        for (capability in listOf("", ""","windowPreviews":2""", ""","windowPreviews":true""", ""","windowPreviews":1.0""")) {
            val choice = WindowChoice()
            val list = WindowList.parse("""{"macName":"Fixture","windows":[],"active":{"none":{}},
                "scopedWindow":true,"windowPicker":{"version":1,"state":"available","previews":1$capability}}""".toByteArray())
            choice.observe(assertNotNull(list), now = 1, isPaired = true, id = "mac")
            val body = assertNotNull(Json.parseObject(assertNotNull(choice.request(2, previews = true))))
            assertEquals(true, body["previews"])
            assertFalse("windowPreviews" in body)
        }
        val extended = WindowPicker.requestBody(previews = true, windowPreviews = true)
        assertNull(WindowPicker.readCommand(extended, supportsPreviews = true))
        assertFalse("windowPreviews" in assertNotNull(Json.parseObject(WindowPicker.requestBody(windowPreviews = true))))
        assertFalse("windowPreviews" in assertNotNull(Json.parseObject(
            WindowPicker.requestBody(allApps = true, previews = true, windowPreviews = true))))
        for (fields in listOf(
            """"action":"request","windowPreviews":true""",
            """"action":"request","previews":true,"windowPreviews":false""",
            """"action":"request","previews":true,"windowPreviews":true,"allApps":true""",
            """"action":"request","previews":true,"windowPreviews":true,"offer":"$offer","page":1""",
            """"action":"request","previews":true,"windowPreviews":true,"offer":"$offer","query":"Draft"""",
            """"action":"choose","offer":"$offer","id":"$first","windowPreviews":true""",
        )) {
            assertNull(WindowPicker.readCommand("{$fields}".toByteArray()))
        }
    }

    @Test fun offscreenPreviewsRequiresAnAdvertisedFreshRunningRequestWithBothPreviewFlags() {
        fun request(advertisement: String, previews: Boolean = true, installed: Boolean = false): Map<String, Any?> {
            val list = WindowList.parse("""{"macName":"Fixture","windows":[],"active":{"none":{}},
                "scopedWindow":true,"windowPicker":{"version":1,"state":"available","previews":1,"allApps":1,
                $advertisement}}""".toByteArray())
            val picker = WindowChoice()
            picker.observe(assertNotNull(list), now = 1, isPaired = true, id = "mac")
            val body = assertNotNull(picker.request(2, installed = installed, previews = previews))
            return assertNotNull(Json.parseObject(body))
        }

        val capabilities = """"windowPreviews":1,"offscreenPreviews":1"""
        val extended = request(capabilities)
        assertEquals(mapOf("action" to "request", "previews" to true, "windowPreviews" to true,
            "offscreenPreviews" to true), extended)
        assertEquals("request", WindowPicker.readCommand(Json.bytes(extended), supportsPreviews = true,
            supportsWindowPreviews = true, supportsOffscreenPreviews = true))
        assertNull(WindowPicker.readCommand(Json.bytes(extended), supportsPreviews = true, supportsWindowPreviews = true))
        assertFalse("offscreenPreviews" in request(""""offscreenPreviews":1"""))
        for (value in listOf("true", "1.0", "2")) {
            assertFalse("offscreenPreviews" in request(""""windowPreviews":1,"offscreenPreviews":$value"""))
        }
        assertFalse("offscreenPreviews" in request(capabilities, previews = false))
        assertFalse("offscreenPreviews" in request(capabilities, installed = true))
        for (invalid in listOf(
            extended - "previews", extended - "windowPreviews", extended + ("offscreenPreviews" to false),
            extended + ("allApps" to true), extended + mapOf("offer" to offer, "page" to 1),
            extended + mapOf("offer" to offer, "query" to "Draft"),
            mapOf("action" to "choose", "offer" to offer, "id" to first, "offscreenPreviews" to true),
        )) {
            assertNull(WindowPicker.readCommand(Json.bytes(invalid)))
        }
    }

    @Test fun optedInOffscreenCardsKeepTheirChoiceAcrossAnEarlyImageAndAnExactOfferUpdate() {
        val badDetail = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
        val hidden = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee"
        val app = "ffffffff-ffff-4fff-8fff-ffffffffffff"
        val parsed = assertNotNull(WindowPicker.parse(Json.parseObject("""{"version":1,"state":"ready","offer":"$offer",
            "choices":[
                {"id":"$first","app":"Notes","title":"One","kind":"window","detail":"Minimized"},
                {"id":"$later","app":"Notes","title":"Two","kind":"window","detail":"Off-screen"},
                {"id":"$badDetail","app":"Notes","title":"Spaces","kind":"window","detail":"Minimized "},
                {"id":"$hidden","app":"Notes","title":"Hidden","kind":"window","detail":"Hidden"},
                {"id":"$app","app":"Notes","title":"App","kind":"app","detail":"Off-screen"}
            ]}""".toByteArray())))
        val choices = parsed.choices
        val catalog = PickerPreviews.Catalog(offer, windowPreviews = true, offscreenPreviews = true)
        val old = PickerPreviews.Catalog(offer, windowPreviews = true)
        val page0 = choices.filterNot { it.id == later }
        catalog.observePage(0, 2, "", page0)
        old.observePage(0, 2, "", page0)
        assertEquals(mapOf(first to PickerPreviews.Card(null, "Minimized")), catalog.cardsFor(choices))
        assertTrue(old.cardsFor(choices).isEmpty())
        assertFalse(old.receive(PickerPreviews.Shot(offer, first, jpeg)))
        assertFalse(catalog.receive(PickerPreviews.Shot(first, first, jpeg)))
        assertFalse(catalog.receive(PickerPreviews.Shot(offer, later, jpeg)))
        assertNull(catalog.cardsFor(choices)[later])
        catalog.observePage(1, 2, "", choices.filter { it.id == later })
        assertEquals(PickerPreviews.Card(jpeg, "Off-screen"), catalog.cardsFor(choices)[later])
        for (id in listOf(badDetail, hidden, app)) {
            assertFalse(catalog.receive(PickerPreviews.Shot(offer, id, jpeg)))
        }
        assertTrue(catalog.receive(PickerPreviews.Shot(offer, first, jpeg)))
        assertEquals(listOf(first, later), catalog.cardsFor(choices).keys.toList())
        assertEquals(PickerPreviews.Card(jpeg, "Minimized"), catalog.cardsFor(choices)[first])
    }

    @Test fun explicitPreviewRequestRefreshesReadyRunningListAfterCatalogSpacing() {
        val choice = WindowChoice()
        fun observe(picker: String, now: Long) {
            val list = WindowList.parse("""{"macName":"Fixture","windows":[],"active":{"none":{}},
                "scopedWindow":true,"windowPicker":$picker}""".toByteArray())
            choice.observe(assertNotNull(list), now = now, isPaired = true, id = "mac")
        }

        observe("""{"version":1,"state":"available","previews":1}""", now = 1)
        assertNotNull(choice.request(2))
        observe("""{"version":1,"state":"ready","previews":1,"offer":"$offer",
            "choices":[{"id":"$first","app":"Notes","title":"Draft","kind":"window"}]}""", now = 3)
        assertEquals(offer, choice.offer(4))
        assertNull(choice.request(4, previews = true, refreshReadyPreviews = true))
        val next = 2 + WindowPicker.CATALOG_SPACING_MS
        assertNull(choice.request(next, previews = true))
        val request = assertNotNull(choice.request(next, previews = true, refreshReadyPreviews = true))
        val command = assertNotNull(Json.parseObject(request))
        assertEquals(true, command["previews"])
        assertFalse("offer" in command)
        assertNull(choice.request(next, previews = true, refreshReadyPreviews = true))
    }
}
