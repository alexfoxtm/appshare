package sill.protocol

import java.util.Base64
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * Kind 218, the Mac's Dock, as the phone takes it: the same rules as the Mac's parser (Tests/checks/mac-dock). Only
 * a paired Mac that advertises it while unlocked is sent anything; an open names two lowercase UUIDs and nothing else.
 */
class MacDockTest {
    private val offer = "1a2b3c4d-5e6f-4a7b-8c9d-0e1f2a3b4c5d"
    private val appA = "2b3c4d5e-6f70-4b8c-9dae-1f2a3b4c5d6e"
    private val appB = "3c4d5e6f-7081-4c9d-aebf-2a3b4c5d6e7f"
    // The smallest bytes the picker's icon check accepts: the PNG signature and a 56×56 IHDR.
    private val icon = Base64.getEncoder().encodeToString(byteArrayOf(-119, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73,
        72, 68, 82, 0, 0, 0, 56, 0, 0, 0, 56, 8, 6, 0, 0, 0))

    private fun list(extra: String) = WindowList.parse(
        """{"macName":"Fixture","windows":[],"active":{"none":{}},"scopedWindow":true$extra}""".toByteArray())!!

    private fun catalog(apps: String, version: Int = 1, order: String = "live", catalogOffer: String = offer) =
        """{"catalog":{"version":$version,"offer":"$catalogOffer","apps":[$apps],"order":"$order","note":"Partial"}}""".toByteArray()

    private fun app(id: String, name: String, running: Boolean = false, png: String? = null) =
        """{"id":"$id","name":"$name","running":$running${png?.let { ",\"iconPNG\":\"$it\"" } ?: ""}}"""

    @Test fun onlyAnUnlockedMacThatAdvertisesItIsSentAnything() {
        assertTrue(MacDock.advertised(list(""","macDock":1""")))
        assertFalse(MacDock.advertised(list("")), "an older Mac: no Dock")
        assertFalse(MacDock.advertised(list(""","macDock":2""")), "another version: no Dock")
        assertFalse(MacDock.advertised(list(""","macDock":1,"locked":true""")), "a locked Mac: no Dock")
        assertFalse(MacDock.advertised(null))
    }

    @Test fun anOpenNamesTwoLowercaseIdsAndNothingElse() {
        assertEquals(mapOf("action" to "request"), Json.parse(MacDock.requestBody()))
        assertEquals(mapOf("action" to "open", "offer" to offer, "id" to appA), Json.parse(MacDock.openBody(offer, appA)!!))
        assertTrue(MacDock.openBody(offer, appA)!!.size <= MacDock.MAX_REQUEST_BYTES)
        assertNull(MacDock.openBody(offer, appA.uppercase()), "an uppercase id")
        assertNull(MacDock.openBody(offer, "/Applications/Calculator.app"), "a path")
        assertNull(MacDock.openBody("com.apple.Terminal", appA), "a bundle id")
    }

    @Test fun aMirrorOpenNamesTheControlGrantItWasTappedUnder() {
        val control = "5b0b7c1e-2f43-4f7a-9d55-3a1f0f2c9e10"
        assertEquals(mapOf("action" to "open", "offer" to offer, "id" to appA, "control" to control),
                     Json.parse(MacDock.openBody(offer, appA, control)!!))
        assertTrue(MacDock.openBody(offer, appA, control)!!.size <= MacDock.MAX_REQUEST_BYTES)
        assertNull(MacDock.openBody(offer, appA, control.uppercase()), "an uppercase control scope")
        assertNull(MacDock.openBody(offer, appA, "control"), "a control scope that is no UUID")
        assertEquals(mapOf("action" to "open", "offer" to offer, "id" to appA), Json.parse(MacDock.openBody(offer, appA, null)!!),
                     "App Windows names no control grant")
    }

    @Test fun aCatalogIsTheMacsDockInItsOrderWithCleanNamesAndValidIcons() {
        val message = MacDock.parse(catalog(app(appA, "Notes\\u0007", running = true, png = "AAAA") + "," + app(appB, "Calendar", png = icon)))
        val parsed = (message as MacDock.Message.CatalogMessage).catalog
        assertEquals(offer, parsed.offer)
        assertEquals(listOf("Notes", "Calendar"), parsed.apps.map { it.name }, "in the Mac's order, controls removed")
        assertEquals(listOf(true, false), parsed.apps.map { it.running })
        assertNull(parsed.apps[0].icon, "a bad icon drops only itself")
        assertNotNull(parsed.apps[1].iconPng())
        assertEquals("Partial", parsed.note)
        assertEquals(MacDock.LIVE_ORDER, parsed.order)
    }

    @Test fun aMalformedCatalogShowsNoDockButTheMacs() {
        assertNull(MacDock.parse(catalog(app(appA, "Notes") + "," + app(appA, "Again"))), "a repeated id")
        assertNull(MacDock.parse(catalog(app(appA.uppercase(), "Notes"))), "an uppercase id")
        assertNull(MacDock.parse(catalog(app(appA, "   "))), "no name")
        assertNull(MacDock.parse(catalog(app(appA, "Notes"), version = 2)), "another version")
        assertNull(MacDock.parse(catalog(app(appA, "Notes"), order = "random")), "an unknown order")
        assertNull(MacDock.parse(catalog(app(appA, "Notes"), catalogOffer = "x")), "a catalog id that is no UUID")
        val many = (0..MacDock.MAX_APPS).map { app("00000000-0000-4000-8000-%012d".format(it), "App $it") }
        assertNotNull(MacDock.parse(catalog(many.dropLast(1).joinToString(","))), "64 apps")
        assertNull(MacDock.parse(catalog(many.joinToString(","))), "65 apps")
        assertNull(MacDock.parse("""{"catalog":{"version":1,"offer":"$offer","apps":[],"order":"live"},"result":{"version":1,"offer":"$offer","id":"$appA","opened":true}}""".toByteArray()),
            "a catalog and a result at once")
        assertNull(MacDock.parse("{}".toByteArray()))
    }

    @Test fun aResultAnswersOneOpen() {
        val message = MacDock.parse("""{"result":{"version":1,"offer":"$offer","id":"$appA","opened":false,"note":"Start Control first."}}""".toByteArray())
        assertEquals(MacDock.Message.ResultMessage(MacDock.Result(offer, appA, false, "Start Control first.")), message)
        assertNull(MacDock.parse("""{"result":{"version":1,"offer":"$offer","id":"$appA"}}""".toByteArray()), "no outcome")
    }

    private val copyOffer = "7a8b9c0d-1e2f-4a3b-8c4d-5e6f708192a3"
    private val copyA = "8b9c0d1e-2f30-4b4c-9d5e-6f708192a3b4"
    private val copyB = "9c0d1e2f-3041-4c5d-ae6f-708192a3b4c5"

    @Test fun anOpenThatCanChooseAndAnOpenCopyStayWithin256Bytes() {
        val control = "5b0b7c1e-2f43-4f7a-9d55-3a1f0f2c9e10"
        val choosing = MacDock.openBody(offer, appA, choose = true)!!
        assertEquals(mapOf("action" to "open", "offer" to offer, "id" to appA, "choose" to true), Json.parse(choosing))
        assertTrue(choosing.size <= MacDock.MAX_REQUEST_BYTES)
        assertTrue(MacDock.openBody(offer, appA, control, choose = true)!!.size <= MacDock.MAX_REQUEST_BYTES)
        assertEquals(mapOf("action" to "open", "offer" to offer, "id" to appA), Json.parse(MacDock.openBody(offer, appA)!!),
            "an older open omits choose")
        val picked = MacDock.openCopyBody(copyOffer, copyA)!!
        assertEquals(mapOf("action" to "openCopy", "offer" to copyOffer, "id" to copyA), Json.parse(picked))
        assertFalse(String(picked).contains("choose"))
        assertTrue(picked.size <= MacDock.MAX_REQUEST_BYTES)
        val mirrorPick = MacDock.openCopyBody(copyOffer, copyA, control)!!
        assertEquals(mapOf("action" to "openCopy", "offer" to copyOffer, "id" to copyA, "control" to control), Json.parse(mirrorPick))
        assertTrue(mirrorPick.size <= MacDock.MAX_REQUEST_BYTES)
        assertNull(MacDock.openCopyBody(copyOffer.uppercase(), copyA), "an uppercase copy offer")
        assertNull(MacDock.openCopyBody(copyOffer, copyA, "on"), "a control scope that is no UUID")
    }

    @Test fun aCopyListRoundTripsAndABadOneDropsTheResult() {
        val copies = MacDock.Copies(copyOffer, listOf(
            MacDock.Copy(copyA, "Claude", "Chat", 1_700_000_000),
            MacDock.Copy(copyB, "Claude (2)", "Hidden", 1_700_000_100),
        ))
        val two = """{"id":"$copyA","label":"Claude","detail":"Chat","launched":1700000000},{"id":"$copyB","label":"Claude (2)","detail":"Hidden","launched":1700000100}"""
        fun choose(opened: Boolean = false, note: String? = null, body: String = two) =
            """{"result":{"version":1,"offer":"$offer","id":"$appA","opened":$opened${note?.let { ""","note":"$it"""" } ?: ""},"choose":{"offer":"$copyOffer","copies":[$body]}}}""".toByteArray()
        assertEquals(MacDock.Message.ResultMessage(MacDock.Result(offer, appA, false, null, copies)), MacDock.parse(choose()))
        assertNull(MacDock.parse(choose(opened = true)), "a copy list that says it opened")
        assertNull(MacDock.parse(choose(note = "Choose it on the Mac.")), "a copy list with a note")
        assertNull(MacDock.parse(choose(body = """{"id":"$copyA","label":"Claude","launched":1700000000}""")), "one copy")
        val nine = (0..8).joinToString(",") { """{"id":"${"00000000-0000-4000-8000-%012d".format(it)}","label":"Claude (${it + 1})","launched":1700000000}""" }
        assertNull(MacDock.parse(choose(body = nine)), "nine copies")
        assertNull(MacDock.parse(choose(body = """{"id":"$copyA","label":"Claude","launched":1},{"id":"$copyA","label":"Claude (2)","launched":2}""")),
            "a duplicate copy id")
        assertNull(MacDock.parse(choose(body = """{"id":"${copyA.uppercase()}","label":"Claude","launched":1},{"id":"$copyB","label":"Claude (2)","launched":2}""")),
            "an uppercase copy id")
        assertNull(MacDock.parse(choose(body = """{"id":"$copyA","label":"   ","launched":1},{"id":"$copyB","label":"Claude (2)","launched":2}""")),
            "a blank copy label")
    }
}
