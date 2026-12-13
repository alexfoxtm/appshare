package sill.protocol

import java.io.ByteArrayOutputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutorService
import java.util.concurrent.TimeUnit
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** Kind 219 on the device: negotiation, the wire, the adjustment's state, and the session's fences both ways. */
class ScopedSliderTest {
    private val scope = "c3333333-3333-4333-8333-333333333333"
    private val nextScope = "d4444444-4444-4444-8444-444444444444"
    private val tap = "a1111111-1111-4111-8111-111111111111"
    private val laterTap = "a5555555-5555-4555-8555-555555555555"
    private val target = "b2222222-2222-4222-8222-222222222222"
    private val nextTarget = "b6666666-6666-4666-8666-666666666666"
    private var edits = 0
    private fun edit(n: Int) = "e000000$n-0000-4000-8000-00000000000$n"
    private val adjuster = ScopedSliderAdjuster { edit(++edits) }

    @Test fun opensAtTheMacsValueAndSendsOneSetPerChangedRelease() {
        assertEquals(1, Payloads.hello("1", "1", "Galaxy", scopedFieldTap = true, scopedSlider = true)["scopedSlider"])
        val list = list()
        assertEquals(scope, ScopedSlider.scope(list))

        // An unevenly stepped slider with its own label: the open shows the Mac's value, a release sends one allowed value.
        adjuster.tapped(scope, tap)
        val stepped = adjuster.open(open(target, tap, """"value":5,"min":0,"max":100,"allowed":[0,5,20,100],"label":"Volume""""), scope)!!
        assertEquals(listOf(3, 1, 5.0, "5"), listOf(stepped.steps, stepped.positionOf(5.0), stepped.confirmed, stepped.format(5.0)))
        val set = adjuster.release(2, from = 1)!!
        assertEquals("""{"op":"set","scope":"$scope","target":"$target","edit":"${edit(1)}","value":20}""", Json.write(set.toMap()))
        assertEquals(set, ScopedSlider.parse(Json.bytes(set.toMap())))
        assertEquals(ScopedSliderAdjuster.Outcome.MOVED, adjuster.result(result(target, edit(1), "set", 20)))
        assertEquals(20.0, adjuster.shown!!.confirmed)
        assertNull(adjuster.release(2, from = 1), "the Mac's value is not sent again")
        assertEquals(100.0, adjuster.release(3, from = 2)!!.value, "a second edit of the same slider")

        // A continuous (or reversed: the Mac's value runs the same way) slider the Mac coerces: the device shows what the
        // Mac holds, not the request.
        adjuster.tapped(scope, laterTap)
        adjuster.open(open(nextTarget, laterTap, """"value":0.25,"min":0,"max":1"""), scope)!!
        val continuous = adjuster.release(810, from = 250)!!
        assertEquals(0.81, continuous.value)
        assertEquals(ScopedSliderAdjuster.Outcome.MOVED, adjuster.result(result(nextTarget, continuous.edit!!, "set", 0.8)))
        assertEquals(listOf(0.8, 800), adjuster.shown!!.let { listOf(it.confirmed, it.positionOf(it.confirmed)) })
        assertEquals("0.8", adjuster.shown!!.format(0.8))

        // Going back to the Mac's value before the first result still sends, in order; the older result moves nothing.
        val away = adjuster.release(250, from = 800)!!
        val back = adjuster.release(800, from = 250)!!
        assertEquals(listOf(0.25, 0.8), listOf(away.value, back.value))
        assertEquals(ScopedSliderAdjuster.Outcome.IGNORED, adjuster.result(result(nextTarget, away.edit!!, "set", 0.25)))
        assertEquals(listOf(0.8, 800), adjuster.shown!!.let { listOf(it.requested, it.positionOf(it.requested!!)) })
        assertEquals(ScopedSliderAdjuster.Outcome.MOVED, adjuster.result(result(nextTarget, back.edit!!, "set", 0.8)))

        // Every selectable value reads apart: a tenth on 0…100, adjacent ticks near zero, each listed value exactly.
        val tenths = ScopedSliderAdjuster.Shown(open(target, tap, """"value":25.4,"min":0,"max":100""", scope), 25.4, null)
        assertEquals(listOf("25.4", "25", "0"), listOf(tenths.format(25.4), tenths.format(25.0), tenths.format(-0.0)))
        val fine = ScopedSliderAdjuster.Shown(open(target, tap, """"value":0,"min":0,"max":100,"allowed":[0,1.0E-8,0.002,100]""", scope), 0.0, null)
        assertEquals(listOf("0", "0.00000001", "0.002", "100"), listOf(0.0, 1e-8, 0.002, 100.0).map(fine::format))
        assertEquals(listOf(1, 2, false), listOf(fine.positionOf(1e-8), fine.positionOf(0.002), fine.same(0.0, 1e-8)))

        // The session hands a current open over, and writes a set for the same share once.
        val opened = mutableListOf<ScopedSlider>()
        session(list, opened) { session, output, receive ->
            receive(open(target, tap, """"value":5,"min":0,"max":100"""))
            assertEquals(listOf(target), opened.map { it.target })
            assertTrue(session.sendScopedSlider(list, set))
            val frame = output().single()
            assertEquals(Kind.SCOPED_SLIDER, frame.kind)
            assertEquals(Json.write(set.toMap()), frame.payload.decodeToString())
        }
    }

    @Test fun staleForeignAndMalformedAdjustmentsChangeAndSendNothing() {
        assertNull(Payloads.hello("1", "1", "Galaxy", scopedSlider = true)["scopedSlider"], "only beside scopedFieldTap")
        assertNull(list(fieldTapScope = null).scopedSlider)
        assertNull(ScopedSlider.scope(list(slider = "")))
        assertNull(ScopedSlider.scope(list(extra = ""","locked":true""")))

        val valid = """"value":5,"min":0,"max":100"""
        for (bad in listOf(
            """{"op":"open","scope":"$scope","target":"$target","value":5,"min":0,"max":100}""",
            """{"op":"open","scope":"$scope","target":"$target","tap":"$tap","value":101,"min":0,"max":100}""",
            """{"op":"open","scope":"$scope","target":"$target","tap":"$tap","value":5,"min":100,"max":0}""",
            """{"op":"open","scope":"$scope","target":"$target","tap":"$tap",$valid,"allowed":[20,5]}""",
            """{"op":"open","scope":"$scope","target":"$target","tap":"$tap",$valid,"allowed":[5]}""",
            """{"op":"open","scope":"$scope","target":"$target","tap":"$tap",$valid,"allowed":[5,200]}""",
            """{"op":"open","scope":"$scope","target":"$target","tap":"$tap",$valid,"label":"${"x".repeat(81)}"}""",
            """{"op":"open","scope":"$scope","target":"$target","tap":"$tap",$valid,"label":null}""",
            """{"op":"open","scope":"${scope.uppercase()}","target":"$target","tap":"$tap",$valid}""",
            """{"op":"set","scope":"$scope","target":"$target","edit":"${edit(1)}","value":5,"min":0}""",
            """{"op":"result","scope":"$scope","target":"$target","edit":"${edit(1)}","status":"maybe"}""",
            """{"op":"result","scope":"$scope","target":"$target","status":"set"}""",
            """{"op":"open","scope":"$scope","target":"$target","tap":"$tap",$valid,"pad":"${"x".repeat(2048)}"}""",
        )) assertNull(ScopedSlider.parse(bad.toByteArray()), bad)

        // An open for an earlier release, another share, or an untagged tap shows nothing.
        adjuster.tapped(scope, tap)
        adjuster.tapped(scope, laterTap)
        assertNull(adjuster.open(open(target, tap, valid), scope))
        assertNull(adjuster.open(open(target, laterTap, valid, nextScope), scope))
        adjuster.tapped(null, null)
        assertNull(adjuster.open(open(target, laterTap, valid), scope))
        assertNull(adjuster.shown)

        // An old edit's result does not move a newer edit; a refusal closes it; nothing answers after it is forgotten.
        adjuster.tapped(scope, tap)
        assertNotNull(adjuster.open(open(target, tap, valid), scope))
        val firstEdit = adjuster.release(400, from = 50)!!.edit!!
        val second = adjuster.release(600, from = 400)!!
        val secondEdit = second.edit!!
        assertEquals(ScopedSliderAdjuster.Outcome.IGNORED, adjuster.result(result(target, firstEdit, "set", 40)))
        assertEquals(ScopedSliderAdjuster.Outcome.IGNORED, adjuster.result(result(nextTarget, secondEdit, "set", 60)))
        assertEquals(5.0, adjuster.shown!!.confirmed)
        assertEquals(ScopedSliderAdjuster.Outcome.CLOSED, adjuster.result(result(target, secondEdit, "refused", null)))
        assertNull(adjuster.shown)
        assertEquals(ScopedSliderAdjuster.Outcome.IGNORED, adjuster.result(result(target, secondEdit, "set", 60)))

        // A touch that ends where it began sends nothing, not the position's rounded 0.25 for the Mac's 0.25049; a write
        // the Mac could not read back closes it without showing any value as confirmed.
        adjuster.tapped(scope, tap)
        assertNotNull(adjuster.open(open(target, tap, """"value":0.25049,"min":0,"max":1"""), scope))
        assertNull(adjuster.release(250, from = 250))
        val unread = adjuster.release(700, from = 250)!!
        assertEquals(ScopedSliderAdjuster.Outcome.CLOSED, adjuster.result(result(target, unread.edit!!, "set", null)))
        assertNull(adjuster.shown)

        // The session drops another share's open, and a queued set whose share was replaced before the write.
        val opened = mutableListOf<ScopedSlider>()
        val list = list()
        session(list, opened) { session, output, receive ->
            receive(open(target, tap, valid, nextScope))
            assertEquals(emptyList(), opened)
            val hold = CountDownLatch(1)
            writer(session).execute { hold.await(5, TimeUnit.SECONDS) }
            assertTrue(session.sendScopedSlider(list, second))
            receive(list(scope = nextScope))
            hold.countDown()
            assertEquals(false, session.sendScopedSlider(list, second))
            assertEquals(emptyList(), output())
        }
    }

    private fun open(target: String, tap: String, numbers: String, scope: String = this.scope) =
        ScopedSlider.parse("""{"op":"open","scope":"$scope","target":"$target","tap":"$tap",$numbers}""".toByteArray())!!

    private fun result(target: String, edit: String, status: String, value: Number?) = ScopedSlider.parse(
        """{"op":"result","scope":"$scope","target":"$target","edit":"$edit","status":"$status"${value?.let { ",\"value\":$it" } ?: ""}}"""
            .toByteArray())!!

    private fun list(scope: String = this.scope, fieldTapScope: String? = scope, slider: String = ""","scopedSlider":1""",
                     extra: String = "") = WindowList.parse("""{
        "active":{"window":{"_0":8}},"scopedWindow":true,"launchID":"launch","scopedFieldTap":1
        ${fieldTapScope?.let { ",\"fieldTapScope\":\"$it\"" } ?: ""}$slider$extra
    }""".toByteArray())!!

    private fun writer(session: Session) =
        Session::class.java.getDeclaredField("writer").apply { isAccessible = true }.get(session) as ExecutorService

    /** A paired session holding [list], writing to memory; [receive] takes a list or a host message as the reader would. */
    private fun session(list: WindowList, opened: MutableList<ScopedSlider>,
                        body: (Session, output: () -> List<Message>, receive: (Any) -> Unit) -> Unit) {
        val session = Session(Target("127.0.0.1", 1, ByteArray(32)), DeviceIdentity.generate(), "Slider fixture", "1", "1",
            object : SessionListener { override fun onScopedSlider(message: ScopedSlider) { opened += message } })
        val output = ByteArrayOutputStream()
        try {
            Session::class.java.getDeclaredField("out").apply { isAccessible = true }.set(session, output)
            val onList = Session::class.java.getDeclaredMethod("onWindowList", WindowList::class.java).apply { isAccessible = true }
            val handle = Session::class.java.getDeclaredMethod("handle", Message::class.java).apply { isAccessible = true }
            onList.invoke(session, list)
            body(session, {
                writer(session).submit {}.get(5, TimeUnit.SECONDS)
                val reader = MessageReader(output.toByteArray().inputStream())
                generateSequence { reader.next() }.toList()
            }) { item ->
                when (item) {
                    is WindowList -> onList.invoke(session, item)
                    is ScopedSlider -> handle.invoke(session, Message(Kind.SCOPED_SLIDER, 0.0, false, Json.bytes(item.toMap())))
                }
            }
        } finally {
            session.close()
        }
    }
}
