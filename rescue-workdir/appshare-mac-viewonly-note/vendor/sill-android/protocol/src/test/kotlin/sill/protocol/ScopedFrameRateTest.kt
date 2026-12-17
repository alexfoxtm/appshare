package sill.protocol

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** Kind 9 cadence for one approved share. The cached viewport never carries the command. */
class ScopedFrameRateTest {
    private val scope = "a1111111-1111-4111-8111-111111111111"

    @Test fun liveGrantTogglesCadenceWithoutEnteringTheCachedViewport() {
        val list = WindowList.parse(live("""{"scope":"$scope","full":false}""").toByteArray())!!
        val offer = list.scopedFrameRate
        assertEquals(ScopedFrameRate(scope, false), offer)
        assertEquals(scope, list.scopedWindowSwitch)
        assertEquals(offer, ScopedFrameRate.offer(list, paired = true, foreground = true, listedHere = true, switching = false, geometryReady = true))

        val geometry = Payloads.viewport(360.0, 736.0, 120, fitSharedWindow = true)
        val cached = Json.write(geometry)
        val sent = ScopedFrameRate.command(geometry, offer!!, offer, full = true)!!
        assertFalse(cached.contains("scopedFrameRate"))
        assertFalse(Json.write(geometry).contains("scopedFrameRate"))
        assertEquals(360.0, sent.double("width"))
        assertEquals(736.0, sent.double("height"))
        assertEquals(120, sent["fps"])
        assertEquals(true, sent["fitSharedWindow"])
        assertEquals(mapOf("scope" to scope, "full" to true), sent["scopedFrameRate"])
        val wire = Json.write(sent)
        assertTrue(wire.contains("\"scopedFrameRate\":{\"scope\":\"$scope\",\"full\":true}"))
        assertFalse(wire == cached)
    }

    @Test fun invalidWireAndStaleGrantDoNotChangeCadence() {
        assertNull(WindowList.parse(live(null).toByteArray())!!.scopedFrameRate)
        assertNull(WindowList.parse(live("\"full\"").toByteArray())!!.scopedFrameRate)
        assertNull(WindowList.parse(live("""{"scope":"${scope.uppercase()}","full":true}""").toByteArray())!!.scopedFrameRate)
        assertNull(WindowList.parse(live("""{"scope":"$scope","full":1}""").toByteArray())!!.scopedFrameRate)
        assertNull(WindowList.parse(live("""{"scope":"$scope"}""").toByteArray())!!.scopedFrameRate)
        assertNull(WindowList.parse(live("""{"full":true}""").toByteArray())!!.scopedFrameRate)
        val other = "b2222222-2222-4222-8222-222222222222"
        assertNull(WindowList.parse(live("""{"scope":"$other","full":true}""").toByteArray())!!.scopedFrameRate)
        assertNull(WindowList.parse(live("""{"scope":"$scope","full":true}""", locked = true).toByteArray())!!.scopedFrameRate)
        assertNull(WindowList.parse(live("""{"scope":"$scope","full":true}""", offConsole = true).toByteArray())!!.scopedFrameRate)
        assertNull(WindowList.parse(live("""{"scope":"$scope","full":false}""", active = """{"desktop":{}}""").toByteArray())!!.scopedFrameRate)
        assertNull(WindowList.parse(live("""{"scope":"$scope","full":true}""", scoped = false).toByteArray())!!.scopedFrameRate)

        val list = WindowList.parse(live("""{"scope":"$scope","full":false}""").toByteArray())!!
        val offer = list.scopedFrameRate!!
        assertNull(ScopedFrameRate.offer(list, paired = false, foreground = true, listedHere = true, switching = false, geometryReady = true))
        assertNull(ScopedFrameRate.offer(list, paired = true, foreground = false, listedHere = true, switching = false, geometryReady = true))
        assertNull(ScopedFrameRate.offer(list, paired = true, foreground = true, listedHere = false, switching = false, geometryReady = true))
        assertNull(ScopedFrameRate.offer(list, paired = true, foreground = true, listedHere = true, switching = true, geometryReady = true))
        assertNull(ScopedFrameRate.offer(list, paired = true, foreground = true, listedHere = true, switching = false, geometryReady = false))

        val geometry = Payloads.viewport(360.0, 736.0, 60)
        assertNull(ScopedFrameRate.command(geometry, offer, offer, full = false))
        assertNull(ScopedFrameRate.command(geometry, offer, null, full = true))
        assertNull(ScopedFrameRate.command(geometry, offer, offer.copy(full = true), full = true))
        assertNull(ScopedFrameRate.command(geometry, offer, offer.copy(scope = other), full = true))
        assertNull(ScopedFrameRate.command(mapOf("width" to 0.0, "height" to 736.0, "fps" to 60), offer, offer, full = true))
        assertNull(ScopedFrameRate.command(geometry + ("scopedFrameRate" to mapOf("scope" to scope, "full" to true)), offer, offer, full = true))
        assertFalse(Json.write(geometry).contains("scopedFrameRate"))
    }

    private fun live(
        rate: String?,
        locked: Boolean = false,
        offConsole: Boolean = false,
        active: String = """{"window":{"_0":7}}""",
        scoped: Boolean = true,
    ): String {
        val keys = buildList {
            add(""""macName":"Mac","windows":[{"id":7,"title":"Notes","appName":"Notes","bundleID":"com.apple.Notes","width":800,"height":600}]""")
            add(""""active":$active""")
            if (scoped) add(""""scopedWindow":true""")
            if (!locked && scoped && active.contains("window")) add(""""scopedWindowSwitch":"$scope"""")
            if (locked) add(""""locked":true""")
            if (offConsole) add(""""offConsole":true""")
            if (rate != null) add(""""scopedFrameRate":$rate""")
        }
        return "{${keys.joinToString(",")}}"
    }
}
