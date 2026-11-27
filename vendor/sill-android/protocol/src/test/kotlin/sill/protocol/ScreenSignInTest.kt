package sill.protocol

import java.io.ByteArrayOutputStream
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class ScreenSignInTest {
    private val token = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
    private val nextToken = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"

    @Test fun helloCarriesTheFlagOnlyWhenAsked() {
        val plain = Payloads.hello("0.0.1", "1", "Galaxy", scopedScroll = true, scopedDivider = true)
        assertFalse(plain.containsKey("screenSignIn"))
        assertFalse(plain.containsKey("screenSignInAccount"))
        assertFalse(plain.containsKey("screenSignInDisplay"))
        assertFalse(plain.containsKey("screenSignInFeedback"))
        assertFalse(plain.containsKey("screenSignInHandoff"))
        assertEquals(1, plain["scopedDivider"])
        val asked = Payloads.hello("0.0.1", "1", "Galaxy", scopedScroll = true, scopedDivider = true, screenSignIn = true)
        assertEquals(1, asked["screenSignIn"])
        assertEquals(1, asked["screenSignInAccount"])
        assertEquals(1, asked["screenSignInDisplay"])
        assertEquals(1, asked["screenSignInFeedback"])
        assertEquals(1, asked["screenSignInHandoff"])
        assertEquals(1, asked["scopedDivider"])
        assertEquals(1, asked["scopedScroll"])
    }

    @Test fun windowListKeepsALowercaseUuidAndDropsAnyOtherShape() {
        val list = locked(token)
        assertEquals(token, list.screenSignIn)
        assertEquals("Mac", locked(token.uppercase()).macName)
        assertNull(locked(token.uppercase()).screenSignIn)
        assertNull(locked("not-a-uuid").screenSignIn)
        assertNull(locked(null).screenSignIn)
        assertNull(locked(null, interactive = true).screenSignInDisplay)
        assertEquals(1, locked(token, interactive = true).screenSignInDisplay)
        assertNull(locked(null, interactive = true, handoff = true).screenSignInHandoff)
        assertNull(locked(token, handoff = true).screenSignInHandoff)
        assertEquals(1, locked(token, interactive = true, handoff = true).screenSignInHandoff)
    }

    @Test fun framesRoundTripAndRejectTheWrongSize() {
        val open = ScreenSignIn.encode(ScreenSignIn.OPEN, token)!!
        assertEquals(37, open.size)
        assertEquals(ScreenSignIn.OPEN, ScreenSignIn.parse(open)!!.op)
        assertEquals(token, ScreenSignIn.parse(open)!!.token)
        assertEquals(0, ScreenSignIn.parse(open)!!.data.size)
        val one = ScreenSignIn.encode(ScreenSignIn.DATA, token, byteArrayOf(7))!!
        assertTrue(ScreenSignIn.parse(one)!!.data.contentEquals(byteArrayOf(7)))
        val full = ByteArray(ScreenSignIn.MAX_DATA) { 3 }
        assertEquals(ScreenSignIn.MAX_DATA, ScreenSignIn.parse(ScreenSignIn.encode(ScreenSignIn.DATA, token, full)!!)!!.data.size)
        assertNull(ScreenSignIn.encode(ScreenSignIn.DATA, token, ByteArray(0)))
        assertNull(ScreenSignIn.encode(ScreenSignIn.DATA, token, ByteArray(ScreenSignIn.MAX_DATA + 1)))
        assertNull(ScreenSignIn.encode(ScreenSignIn.CLOSE, token, byteArrayOf(1)))
        assertNull(ScreenSignIn.encode(ScreenSignIn.ACK, token, byteArrayOf(1)))
        for (op in listOf(ScreenSignIn.HANDOFF, ScreenSignIn.RELEASE, ScreenSignIn.RENEW)) {
            assertEquals(op, ScreenSignIn.parse(ScreenSignIn.encode(op, token)!!)?.op)
            assertNull(ScreenSignIn.encode(op, token, byteArrayOf(1)))
        }
        assertNull(ScreenSignIn.encode(ScreenSignIn.OPEN, token, byteArrayOf(3)))
        assertNull(ScreenSignIn.encode(ScreenSignIn.OPEN, token.uppercase()))
        assertNull(ScreenSignIn.encode(ScreenSignIn.ERROR, token, "unlocked".toByteArray()))
        val locked = ScreenSignIn.encode(ScreenSignIn.ERROR, token, ScreenSignIn.LOCKED.toByteArray())!!
        assertEquals(ScreenSignIn.LOCKED, ScreenSignIn.parse(locked)!!.data.toString(Charsets.US_ASCII))
    }

    @Test fun noticesStayDistinctAndUnlockIsNotOneOfThem() {
        assertEquals("Apple accepted your password. Unlock your Mac at its Lock Screen to continue.", ScreenSignIn.notice(ScreenSignIn.LOCKED))
        assertEquals("The Mac didn’t accept that sign-in.", ScreenSignIn.notice(ScreenSignIn.DENIED))
        assertEquals("Screen Sharing is turned off on your Mac.", ScreenSignIn.notice(ScreenSignIn.UNAVAILABLE))
        assertNotEquals(ScreenSignIn.notice(ScreenSignIn.DENIED), ScreenSignIn.notice(ScreenSignIn.UNAVAILABLE))
        assertNotEquals(ScreenSignIn.notice(ScreenSignIn.LOCKED), ScreenSignIn.notice(ScreenSignIn.DENIED))
        assertEquals("3b2a5143cf8771ee91e6baa50075ab69039e34e2f56c23457269244140720aae", ScreenSignIn.PAGE_SHA256)
        assertEquals("https://appassets.androidplatform.net/assets/signin/index.html", ScreenSignIn.PAGE_URL)
    }

    @Test fun offerIsOnlyTheLivePairedOnConsoleLock() {
        val list = locked(token)
        assertEquals(token, ScreenSignIn.offer(list, paired = true, live = true))
        assertNull(ScreenSignIn.offer(list, paired = false, live = true))
        assertNull(ScreenSignIn.offer(list, paired = true, live = false))
        assertNull(ScreenSignIn.offer(locked(token, offConsole = true), true, true))
        assertNull(ScreenSignIn.offer(locked(token, lockedFlag = false), true, true))
        assertNull(ScreenSignIn.offer(locked(null), true, true))
    }

    @Test fun oneChunkEachWayAndThePageMustAcceptHostBytes() {
        val link = ScreenSignInLink()
        val list = locked(token)
        assertTrue(link.begin(list, true, true, 1_000).showPage)
        val open = link.onJs("""{"type":"ready"}""", 1_100)
        assertEquals(ScreenSignIn.OPEN, ScreenSignIn.parse(open.writes.single())!!.op)
        assertFalse(open.sent)
        val ready = ScreenSignIn.encode(ScreenSignIn.READY, token)!!
        assertTrue(link.onWire(ready, 1_200).writes.isEmpty())
        val first = link.onJs("""{"type":"send","data":"${ScreenSignIn.encodeBase64(byteArrayOf(1, 2))}"}""", 1_300)
        assertEquals(1, first.writes.size)
        assertFalse(first.sent)
        val second = link.onJs("""{"type":"send","data":"${ScreenSignIn.encodeBase64(byteArrayOf(3))}"}""", 1_400)
        assertTrue(second.writes.isEmpty())
        val ack = link.onWire(ScreenSignIn.encode(ScreenSignIn.ACK, token)!!, 1_500)
        assertTrue(ack.sent)
        assertEquals(3, ScreenSignIn.parse(ack.writes.single())!!.data[0])
        val host = byteArrayOf(9, 8, 7)
        val inbound = link.onWire(ScreenSignIn.encode(ScreenSignIn.DATA, token, host)!!, 1_600)
        assertEquals(ScreenSignIn.encodeBase64(host), inbound.deliver)
        assertTrue(inbound.writes.isEmpty())
        val gen = link.generation
        val again = link.onWire(ScreenSignIn.encode(ScreenSignIn.DATA, token, byteArrayOf(1))!!, 1_700)
        assertNull(again.deliver)
        assertTrue(again.hidePage)
        assertTrue(link.viewerAccepted(gen, true, 1_800).writes.isEmpty())
        assertNull(link.offered(list, true, true))
        val accepted = openLink()
        val incoming = accepted.onWire(ScreenSignIn.encode(ScreenSignIn.DATA, token, host)!!, 1_600)
        assertEquals(ScreenSignIn.encodeBase64(host), incoming.deliver)
        assertEquals(ScreenSignIn.ACK, ScreenSignIn.parse(accepted.viewerAccepted(accepted.generation, true, 1_700).writes.single())!!.op)
    }

    @Test fun accountReachesThePageBeforeTheFirstHostChunk() {
        val name = "\ufeffdév\"local"
        val link = ScreenSignInLink()
        link.begin(locked(token), true, true, 1_000)
        link.onJs("""{"type":"ready"}""", 1_100)
        val ready = ScreenSignIn.encode(ScreenSignIn.READY, token, name.encodeToByteArray())!!
        assertEquals(name, link.onWire(ready, 1_200).accountName)
        val host = byteArrayOf(1, 2, 3)
        val held = link.onWire(ScreenSignIn.encode(ScreenSignIn.DATA, token, host)!!, 1_300)
        assertNull(held.deliver)
        assertTrue(held.writes.isEmpty())
        assertNull(link.accountAccepted(link.generation - 1, true).deliver)
        val accepted = link.accountAccepted(link.generation, true)
        assertEquals(ScreenSignIn.encodeBase64(host), accepted.deliver)
        assertTrue(accepted.writes.isEmpty())
        val ack = link.viewerAccepted(link.generation, true, 1_400)
        assertEquals(ScreenSignIn.ACK, ScreenSignIn.parse(ack.writes.single())!!.op)
    }

    @Test fun malformedOrRejectedAccountNamesNeverReachAuthentication() {
        val ready = ScreenSignIn.encode(ScreenSignIn.READY, token)!!
        assertNull(ScreenSignIn.parse(ready)!!.accountName)
        val maxName = "é".repeat(31) + "a"
        assertEquals(maxName, ScreenSignIn.parse(ready + maxName.encodeToByteArray())!!.accountName)
        val invalidNames = listOf(
            byteArrayOf(0xC3.toByte(), 0x28), byteArrayOf(0),
            "a\u0085b".encodeToByteArray(), "é".repeat(32).encodeToByteArray(),
        )
        for (invalid in invalidNames) {
            assertNull(ScreenSignIn.parse(ready + invalid))
            assertNull(ScreenSignIn.encode(ScreenSignIn.READY, token, invalid))
        }
        val link = ScreenSignInLink()
        link.begin(locked(token), true, true, 1_000)
        link.onJs("""{"type":"ready"}""", 1_100)
        link.onWire(ready + "local-account".encodeToByteArray(), 1_200)
        val chunk = ScreenSignIn.encode(ScreenSignIn.DATA, token, byteArrayOf(1))!!
        assertNull(link.onWire(chunk, 1_300).deliver)
        val rejected = link.accountAccepted(link.generation, false)
        assertNull(rejected.deliver)
        assertTrue(rejected.hidePage)
        assertEquals(ScreenSignIn.CLOSE, ScreenSignIn.parse(rejected.writes.single())!!.op)
    }

    @Test fun interactiveConsentGatesPictureAndValidatedInputsUntilTheGrantEnds() {
        val link = ScreenSignInLink()
        val list = locked(token, interactive = true)
        assertTrue(link.interactiveOffered(list, true, true))
        assertFalse(link.interactiveOffered(list, false, true))
        assertTrue(link.begin(list, true, true, 1_000).showPage)
        val open = link.onJs("""{"type":"ready"}""", 1_100)
        assertTrue(ScreenSignIn.parse(open.writes.single())!!.data.contentEquals(byteArrayOf(1)))
        val ready = ScreenSignIn.encode(ScreenSignIn.READY, token, "local-account".encodeToByteArray())!!
        assertTrue(link.onWire(ready, 1_200).interactive)
        link.accountAccepted(link.generation, true)

        val jpeg = byteArrayOf(0xff.toByte(), 0xd8.toByte(), 0xff.toByte(), 0xd9.toByte())
        val picture = ScreenSignIn.encode(ScreenSignIn.PICTURE, token, jpeg)!!
        assertEquals(ScreenSignIn.encodeBase64(jpeg), link.onWire(picture, 1_300).picture)
        val pointer = byteArrayOf(5, 1, 0, 0, -1, -1, 5, 0, 0, 0, -1, -1)
        link.onJs(input(pointer), 1_350)
        assertNull(link.takeInput(1_350))
        val pictureAck = link.viewerAccepted(link.generation, true, 1_400)
        assertEquals(ScreenSignIn.ACK, ScreenSignIn.parse(pictureAck.writes.single())!!.op)
        for ((i, action) in listOf(pointer, keyPair(0xff0d)).withIndex()) {
            val now = 1_450L + i * ScreenSignIn.INPUT_PAIR_INTERVAL_MS
            link.onJs(input(action), now)
            val written = link.takeInput(now)!!.map { ScreenSignIn.parse(it)!! }
            assertTrue(written.all { it.op == ScreenSignIn.INTERACTION })
            assertTrue(written.flatMap { it.data.toList() }.toByteArray().contentEquals(action))
            link.inputWritten(link.generation, now)
        }
        assertFalse(link.tick(11_500).hidePage)
        assertTrue(link.onList(locked(token), true, true, 11_600).hidePage)
        link.onJs(input(pointer), 11_700)
        assertNull(link.takeInput(11_700))
    }

    @Test fun missingConsentAndMalformedDisplayFramesFailClosed() {
        val legacy = openLink()
        val jpeg = byteArrayOf(0xff.toByte(), 0xd8.toByte(), 0xff.toByte(), 0xd9.toByte())
        val picture = ScreenSignIn.encode(ScreenSignIn.PICTURE, token, jpeg)!!
        val denied = legacy.onWire(picture, 1_350)
        assertNull(denied.picture)
        assertTrue(denied.hidePage)
        assertNull(ScreenSignIn.encode(ScreenSignIn.PICTURE, token, byteArrayOf(1, 2, 3, 4)))
        assertNull(ScreenSignIn.encode(ScreenSignIn.PICTURE, token, ByteArray(ScreenSignIn.MAX_PICTURE + 1)))
        assertNull(ScreenSignIn.encode(ScreenSignIn.INTERACTION, token, byteArrayOf(5, 2, 0, 0, 0, 0)))
        assertNull(ScreenSignIn.encode(ScreenSignIn.INTERACTION, token, byteArrayOf(4, 1, 0, 0, 1, 0, -40, 0)))
        val link = ScreenSignInLink()
        link.begin(locked(token, interactive = true), true, true, 1_000)
        link.onJs("""{"type":"ready"}""", 1_100)
        val emptyReady = ScreenSignIn.encode(ScreenSignIn.READY, token)!!
        assertTrue(link.onWire(emptyReady, 1_200).hidePage)
        val display = interactiveLink()
        display.onWire(picture(), 1_500)
        val refused = display.viewerAccepted(display.generation, false, 1_600)
        assertEquals(ScreenSignIn.Failure.PICTURE, refused.failure)
        assertEquals(ScreenSignIn.Failure.PICTURE.copy, display.notice)
    }

    @Test fun committedTextPacesPairedEventsWhilePicturesRefresh() {
        val session = Session(
            Target("127.0.0.1", 1, ByteArray(32), plain = false),
            DeviceIdentity.generate(), "Galaxy", "0.0.1", "1", object : SessionListener {},
        )
        // Exercise the real writer without a socket, credential or device.
        val writes = LinkedBlockingQueue<ByteArray>()
        val output = object : ByteArrayOutputStream() {
            override fun flush() {
                writes.add(toByteArray())
                reset()
            }
        }
        fun expect(op: Int, message: Message?) {
            assertEquals(Kind.SCREEN_SIGN_IN, message?.kind)
            assertEquals(op, message?.payload?.let(ScreenSignIn::parse)?.op)
        }
        try {
            Session::class.java.getDeclaredField("windowList").apply { isAccessible = true }
                .set(session, locked(token, interactive = true))
            Session::class.java.getDeclaredField("out").apply { isAccessible = true }.set(session, output)
            val link = interactiveLink { frame ->
                assertEquals(ScreenSignIn.WriteResult.QUEUED, session.sendScreenSignIn(frame))
            }
            expect(ScreenSignIn.OPEN, MessageReader(writes.takeFlush().inputStream()).next())
            expect(ScreenSignIn.ACK, MessageReader(writes.takeFlush().inputStream()).next())

            val keys = "Synthetic IME commit across multiple screen refreshes 🧪".codePoints().toArray()
                .map { if (it < 0x100) it else 0x01000000 + it }
            val pairs = (keys + 0xff0d).map { keyPair(it) }
            val batch = pairs.dropLast(1).flatMap { it.toList() }.toByteArray()
            val admitted = link.onJs(input(batch), 1_500)
            assertFalse(admitted.hidePage)
            assertTrue(admitted.writes.isEmpty())
            link.onJs(input(pairs.last()), 1_501)
            val gen = link.generation
            val completed = LinkedBlockingQueue<Boolean>()
            var time = 1_502L
            var refreshes = 0
            for ((index, expected) in pairs.withIndex()) {
                val frames = link.takeInput(time)!!
                assertEquals(ScreenSignIn.WriteResult.QUEUED, session.sendScreenSignInInput(frames) { completed.add(it) })
                if (index % 11 == 0) {
                    val refreshed = link.onWire(picture(), time + 1)
                    assertTrue(refreshed.picture != null)
                    val ack = link.viewerAccepted(gen, true, time + 3)
                    assertEquals(ScreenSignIn.WriteResult.QUEUED, session.sendScreenSignIn(ack.writes.single()))
                    refreshes++
                }
                val pair = MessageReader(writes.takeFlush().inputStream())
                val down = pair.next()
                val up = pair.next()
                expect(ScreenSignIn.INTERACTION, down)
                expect(ScreenSignIn.INTERACTION, up)
                assertTrue((ScreenSignIn.parse(down!!.payload)!!.data + ScreenSignIn.parse(up!!.payload)!!.data)
                    .contentEquals(expected))
                assertNull(pair.next())
                if (index % 11 == 0) {
                    expect(ScreenSignIn.ACK, MessageReader(writes.takeFlush().inputStream()).next())
                }
                assertNull(link.takeInput(time + 100))
                assertEquals(true, completed.poll(3, TimeUnit.SECONDS))
                val flushed = time + 105
                link.inputWritten(gen, flushed)
                time = flushed + ScreenSignIn.INPUT_PAIR_INTERVAL_MS
                assertNull(link.takeInput(time - 1))
            }
            assertTrue(refreshes > 2)
            assertNull(link.takeInput(time))
            assertTrue(link.busy)
        } finally {
            session.close()
        }
    }

    @Test fun cancelOrWriterCapacityDropsQueuedInputAndIgnoresTheOldWriter() {
        for (cancelled in listOf(true, false)) {
            val link = interactiveLink()
            val old = link.generation
            val batch = ByteArray(16 * 64).also { bytes ->
                repeat(64) { keyPair(0x31).copyInto(bytes, it * 16) }
            }
            link.onJs(input(batch), 1_500)
            assertEquals(2, link.takeInput(1_500)!!.size)
            val closed = if (cancelled) link.clear(ScreenSignInLink.Cause.CANCEL, 1_510)
            else link.writeRejected(ScreenSignIn.WriteResult.WRITER_CAPACITY)
            assertTrue(closed.hidePage)
            assertEquals(ScreenSignIn.CLOSE, ScreenSignIn.parse(closed.writes.single())!!.op)
            assertEquals(if (cancelled) null else ScreenSignIn.Failure.WRITER_CAPACITY.copy, link.notice)
            link.inputWritten(old, 1_520)
            assertNull(link.takeInput(2_000))
            assertNull(link.inputDelay(2_000))
        }

        val overflow = interactiveLink()
        val fullBatch = ByteArray(16 * 128).also { bytes ->
            repeat(128) { keyPair(0x32).copyInto(bytes, it * 16) }
        }
        repeat(2) { assertFalse(overflow.onJs(input(fullBatch), 1_500).hidePage) }
        val overLimit = overflow.onJs(input(keyPair(0x33)), 1_500)
        assertTrue(overLimit.hidePage)
        assertEquals(ScreenSignIn.Failure.BRIDGE_CAPACITY, overLimit.failure)
        assertNull(overflow.takeInput(1_500))

        val protocol = interactiveLink()
        val duplicate = ScreenSignIn.encode(ScreenSignIn.READY, token, "local-account".encodeToByteArray())!!
        val rejected = protocol.onWire(duplicate, 1_500)
        assertEquals(ScreenSignIn.Failure.PROTOCOL, rejected.failure)
        assertEquals(ScreenSignIn.CLOSE, ScreenSignIn.parse(rejected.writes.single())!!.op)
        assertTrue(protocol.onWire(duplicate, 1_600).writes.isEmpty())
        val unexpectedAck = interactiveLink().onWire(ScreenSignIn.encode(ScreenSignIn.ACK, token)!!, 1_500)
        assertEquals(ScreenSignIn.Failure.PROTOCOL, unexpectedAck.failure)
        assertEquals(ScreenSignIn.CLOSE, ScreenSignIn.parse(unexpectedAck.writes.single())!!.op)
    }

    @Test fun handoffClosesThePortalAndRenewsInEitherUnlockOrder() {
        for (handoffFirst in listOf(true, false)) {
            val output = LinkedBlockingQueue<ByteArray>()
            val session = Session(
                Target("127.0.0.1", 1, ByteArray(32), plain = false),
                DeviceIdentity.generate(), "Galaxy", "0.0.1", "1", object : SessionListener {},
            )
            val scope = locked(token, interactive = true, handoff = true)
            val windowList = Session::class.java.getDeclaredMethod("onWindowList", WindowList::class.java)
                .apply { isAccessible = true }
            val receive = Session::class.java.getDeclaredMethod("handle", Message::class.java).apply { isAccessible = true }
            val link = ScreenSignInLink()
            fun send(move: ScreenSignInLink.Move) {
                for (frame in move.writes) {
                    assertEquals(ScreenSignIn.WriteResult.QUEUED, session.sendScreenSignIn(frame, move.acceptedPicture))
                }
            }
            fun expectWrite(op: Int): ScreenSignIn.Frame {
                val message = MessageReader(output.takeFlush().inputStream()).next()!!
                assertEquals(Kind.SCREEN_SIGN_IN, message.kind)
                return ScreenSignIn.parse(message.payload)!!.also {
                    assertEquals(op, it.op)
                    assertEquals(token, it.token)
                }
            }
            fun observe(list: WindowList, now: Long): ScreenSignInLink.Move {
                windowList.invoke(session, list)
                return link.onList(list, true, true, now)
            }
            try {
                Session::class.java.getDeclaredField("out").apply { isAccessible = true }.set(session,
                    object : ByteArrayOutputStream() {
                        override fun flush() {
                            output.add(toByteArray())
                            reset()
                        }
                    },
                )
                observe(scope, 1_000)
                assertTrue(link.handoffOffered(scope, true, true))
                link.begin(scope, true, true, 1_000)
                send(link.onJs("""{"type":"ready"}""", 1_100))
                assertTrue(expectWrite(ScreenSignIn.OPEN).data.contentEquals(byteArrayOf(2)))
                link.onWire(ScreenSignIn.encode(ScreenSignIn.READY, token, "local-account".encodeToByteArray())!!, 1_200)
                val pageGen = link.generation
                link.accountAccepted(pageGen, true)
                link.onWire(picture(), 1_300)
                send(link.viewerAccepted(pageGen, true, 1_400))
                expectWrite(ScreenSignIn.ACK)
                val premature = ScreenSignIn.encode(ScreenSignIn.RENEW, token)!!
                assertEquals(ScreenSignIn.WriteResult.STALE_SCOPE, session.sendScreenSignIn(premature))
                val wrongRelease = ScreenSignIn.encode(ScreenSignIn.RELEASE, nextToken)!!
                assertEquals(ScreenSignIn.WriteResult.STALE_SCOPE, session.sendScreenSignIn(wrongRelease))
                link.onJs(input(keyPair(0x41)), 1_500)

                val absent = locked(null).copy(scopedWindow = true)
                val unlocked = absent.copy(locked = null)
                if (!handoffFirst) {
                    val waiting = observe(absent, 1_600)
                    assertTrue(waiting.hidePage)
                    assertTrue(waiting.writes.isEmpty())
                    assertTrue(observe(unlocked, 1_650).writes.isEmpty())
                }
                val handoff = ScreenSignIn.encode(ScreenSignIn.HANDOFF, token)!!
                receive.invoke(session, Message(Kind.SCREEN_SIGN_IN, 0.0, false, handoff))
                val retained = link.onWire(handoff, 1_700)
                assertEquals(handoffFirst, retained.hidePage)
                assertFalse(link.portalOpen)
                assertNull(link.takeInput(1_700))
                assertTrue(link.viewerAccepted(pageGen, true, 1_700).writes.isEmpty())
                send(retained)
                expectWrite(ScreenSignIn.RENEW)
                val inputPair = ScreenSignIn.inputPairs(ScreenSignIn.encodeBase64(keyPair(0x41)))!!.single()
                val frames = listOf(inputPair.first, inputPair.second).map {
                    ScreenSignIn.encode(ScreenSignIn.INTERACTION, token, it)!!
                }
                assertEquals(ScreenSignIn.WriteResult.STALE_SCOPE, session.sendScreenSignInInput(frames) {})
                if (handoffFirst) assertTrue(observe(unlocked, 1_750).writes.isEmpty())
                for (op in listOf(ScreenSignIn.OPEN, ScreenSignIn.ACK)) {
                    assertEquals(ScreenSignIn.WriteResult.STALE_SCOPE,
                        session.sendScreenSignIn(ScreenSignIn.encode(op, token)!!))
                }

                assertTrue(link.tick(6_699).writes.isEmpty())
                // onList may perform the due heartbeat as the one-app session starts streaming.
                send(observe(unlocked.copy(active = Source.Window(21)), 6_700))
                expectWrite(ScreenSignIn.RENEW)
                val stopped = observe(scope.copy(screenSignIn = nextToken), 6_750)
                send(stopped)
                expectWrite(ScreenSignIn.RELEASE)
                assertFalse(link.busy)
                assertTrue(link.tick(12_000).writes.isEmpty())
                assertEquals(ScreenSignIn.WriteResult.STALE_SCOPE, session.sendScreenSignIn(premature))
            } finally {
                session.close()
            }
        }
    }

    @Test fun handoffPendingWindowAndRevocationsFailClosed() {
        fun operation(move: ScreenSignInLink.Move) = move.writes.singleOrNull()?.let(ScreenSignIn::parse)?.op
        val handoff = ScreenSignIn.encode(ScreenSignIn.HANDOFF, token)!!
        val absent = locked(null).copy(scopedWindow = true)
        val unlocked = absent.copy(locked = false)

        val legacy = interactiveLink()
        assertEquals(ScreenSignIn.CLOSE, operation(legacy.onWire(handoff, 1_500)))
        val notViewed = interactiveLink(handoff = true, firstPicture = false)
        assertEquals(ScreenSignIn.RELEASE, operation(notViewed.onWire(handoff, 1_500)))

        for (cause in listOf(ScreenSignInLink.Cause.CANCEL, ScreenSignInLink.Cause.FOREGROUND, ScreenSignInLink.Cause.DISCONNECT)) {
            val pending = interactiveLink(handoff = true)
            assertTrue(pending.onList(absent, true, true, 1_500).hidePage)
            assertEquals(ScreenSignIn.RELEASE, operation(pending.clear(cause, 1_600)))
            assertNull(operation(pending.onWire(handoff, 1_650)))
        }
        for (replacement in listOf(absent.copy(offConsole = true), absent.copy(launchID = "different"),
                                  unlocked.copy(scopedWindow = false), unlocked.copy(active = Source.Desktop))) {
            val pending = interactiveLink(handoff = true)
            pending.onList(absent, true, true, 1_500)
            assertEquals(ScreenSignIn.RELEASE, operation(pending.onList(replacement, true, true, 1_600)))
            assertNull(operation(pending.onWire(handoff, 1_650)))
        }
        val expired = interactiveLink(handoff = true)
        expired.onList(unlocked, true, true, 1_500)
        assertEquals(ScreenSignIn.RELEASE, operation(expired.onWire(handoff, 4_500)))
        assertNull(operation(expired.tick(8_000)))

        val retained = interactiveLink(handoff = true)
        assertEquals(ScreenSignIn.RENEW, operation(retained.onWire(handoff, 1_500)))
        assertEquals(ScreenSignIn.RELEASE, operation(retained.onWire(picture(), 1_600)))
        assertFalse(retained.portalOpen)
    }

    @Test fun theSendQueueIsBoundedAndNothingRetries() {
        val link = openLink()
        link.onJs(send(byteArrayOf(1)), 2_000)
        repeat(ScreenSignIn.QUEUE_LIMIT) { link.onJs(send(byteArrayOf((it + 2).toByte())), 2_100) }
        val overflow = link.onJs(send(byteArrayOf(99)), 2_200)
        assertEquals(ScreenSignIn.CLOSE, ScreenSignIn.parse(overflow.writes.single())!!.op)
        assertTrue(overflow.hidePage)
        assertNull(link.offered(locked(token), true, true))
        assertTrue(link.onList(locked(token), true, true, 2_300).writes.isEmpty())
        assertTrue(link.begin(locked(token), true, true, 2_400).writes.isEmpty())
        assertFalse(link.begin(locked(token), true, true, 2_400).showPage)
        val fresh = link.onList(locked(nextToken), true, true, 2_500)
        assertTrue(fresh.clearNotice)
        assertEquals(nextToken, link.offered(locked(nextToken), true, true))
        assertFalse(fresh.showPage)
    }

    @Test fun hostErrorsDoNotUnlockAndTheSameTokenIsSpent() {
        val link = openLink()
        val denied = link.onWire(ScreenSignIn.encode(ScreenSignIn.ERROR, token, ScreenSignIn.DENIED.toByteArray())!!, 3_000)
        assertEquals(ScreenSignIn.DENIED, denied.closed)
        assertEquals(ScreenSignIn.DENIED_COPY, link.notice)
        assertNull(link.offered(locked(token), true, true))
        val other = openLink()
        val unavailable = other.onWire(ScreenSignIn.encode(ScreenSignIn.ERROR, token, ScreenSignIn.UNAVAILABLE.toByteArray())!!, 3_000)
        assertEquals(ScreenSignIn.UNAVAILABLE_COPY, other.notice)
        assertNotEquals(denied.closed, unavailable.closed)
        val third = openLink()
        val stillLocked = third.onWire(ScreenSignIn.encode(ScreenSignIn.ERROR, token, ScreenSignIn.LOCKED.toByteArray())!!, 3_000)
        assertEquals(ScreenSignIn.LOCKED, stillLocked.closed)
        assertEquals(ScreenSignIn.LOCKED_COPY, third.notice)
        assertNull(third.offered(locked(token), true, true))
        assertFalse(third.onList(locked(nextToken), true, true, 3_100).clearNotice)
        assertEquals(ScreenSignIn.LOCKED_COPY, third.notice)
        assertEquals(nextToken, third.offered(locked(nextToken), true, true))
        assertTrue(third.onList(locked(nextToken, lockedFlag = false), true, true, 3_200).clearNotice)
        assertNull(third.notice)

        val interactive = interactiveLink()
        interactive.revokeInput(interactive.generation)
        val gracefullyClosed = interactive.onWire(ScreenSignIn.encode(ScreenSignIn.CLOSE, token)!!, 3_000)
        assertTrue(gracefullyClosed.hidePage)
        assertTrue(gracefullyClosed.writes.isEmpty())
        assertEquals("Waiting for your Mac to unlock…", interactive.notice)
        assertFalse(interactive.onList(locked(nextToken), true, true, 3_100).clearNotice)
        assertTrue(interactive.onList(locked(nextToken, lockedFlag = false), true, true, 3_200).clearNotice)
        val failed = interactiveLink()
        val closed = failed.onWire(ScreenSignIn.encode(ScreenSignIn.ERROR, token, ScreenSignIn.CLOSED.toByteArray())!!, 3_000)
        assertTrue(closed.writes.isEmpty())
        assertEquals(ScreenSignIn.CLOSED_COPY, failed.notice)
    }

    @Test fun onlyTheClearedLockFlagEndsTheWait() {
        val link = openLink()
        val cleared = link.onList(locked(token, lockedFlag = false), true, true, 4_000)
        assertTrue(cleared.hidePage)
        assertNull(link.notice)
        assertTrue(cleared.writes.isEmpty() || ScreenSignIn.parse(cleared.writes.single())!!.op == ScreenSignIn.CLOSE)
        assertNull(link.offered(locked(token, lockedFlag = false), true, true))
        val coolingDown = locked(token, feedback = "cooldown")
        assertEquals(ScreenSignIn.Feedback.COOLDOWN.copy, link.feedback(coolingDown, true, true))
        assertNull(link.offered(coolingDown, true, true))
        assertNull(link.feedback(coolingDown, false, true))
        assertNull(link.feedback(coolingDown, true, false))
        assertNull(link.feedback(locked(token, offConsole = true, feedback = "busy"), true, true))
        assertNull(link.feedback(locked(token, lockedFlag = false, feedback = "limit"), true, true))
        assertNull(link.feedback(locked(nextToken, feedback = "busy"), true, true))
        assertNull(locked(null, feedback = "unknown").screenSignInStatus)
        assertNull(ScreenSignIn.offer(locked(token, offConsole = true), true, true))
    }

    @Test fun javascriptCannotAskForTheConsole() {
        val link = openLink()
        val spoof = link.onJs("""{"type":"error","code":"unlocked"}""", 5_000)
        assertEquals(ScreenSignIn.CLOSED, spoof.closed)
        assertNull(link.offered(locked(token), true, true))
        assertNull(ScreenSignIn.parseJs("""{"type":"console"}"""))
        assertNull(ScreenSignIn.parseJs("""{"type":"send","data":1}"""))
    }

    @Test fun dataStaysOpaque() {
        val raw = "RFB 003.008\n".toByteArray() + byteArrayOf(1, 0, 0, 0)
        val frame = ScreenSignIn.encode(ScreenSignIn.DATA, token, raw)!!
        assertTrue(ScreenSignIn.parse(frame)!!.data.contentEquals(raw))
        assertFalse(frame.size == 1)
    }

    @Test fun leavingBeforeOpenDoesNotSpendTheToken() {
        val link = ScreenSignInLink()
        link.begin(locked(token), true, true, 100)
        val gone = link.clear(ScreenSignInLink.Cause.FOREGROUND, 150)
        assertTrue(gone.writes.isEmpty())
        assertEquals(token, link.offered(locked(token), true, true))
    }

    @Test fun aQuietSessionRefusesTheFrame() {
        val session = Session(
            Target("127.0.0.1", 1, ByteArray(32), plain = false),
            DeviceIdentity.generate(), "Galaxy", "0.0.1", "1", object : SessionListener {},
        )
        try {
            assertEquals(ScreenSignIn.WriteResult.STALE_SCOPE, session.sendScreenSignIn(ScreenSignIn.encode(ScreenSignIn.OPEN, token)!!))
            assertEquals(ScreenSignIn.WriteResult.STALE_SCOPE, session.sendScreenSignIn(ScreenSignIn.encode(ScreenSignIn.READY, token)!!))
        } finally {
            session.close()
        }
    }

    @Test fun postAuthUnlockReturnsToFreshChooseAppOfferWithClosedLastSharedRow() {
        val macId = "mac-1"
        val offerId = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
        val choiceId = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
        val appId = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
        val lockedList = locked(token, interactive = true, handoff = true)
        val choice = WindowChoice()
        val link = interactiveLink(handoff = true)

        // While locked, no chooser is offered and no request can be sent.
        choice.observe(lockedList, 1_000, true, macId)
        assertFalse(choice.offered)
        assertNull(choice.request(1_000))
        assertFalse(WindowPicker.canSend(lockedList))

        // Verified unlock hands off Apple Screen Sharing and publishes an unlocked Choose App offer.
        val handoffFrame = ScreenSignIn.encode(ScreenSignIn.HANDOFF, token)!!
        val retained = link.onWire(handoffFrame, 1_500)
        assertTrue(retained.hidePage)
        assertFalse(link.portalOpen)
        val unlockedAvailable = WindowList.parse(
            """{"macName":"Mac","windows":[],"active":{"none":{}},"scopedWindow":true,"launchID":"launch-1","windowPicker":{"version":1,"state":"available","icons":1,"reopenLast":1}}""".toByteArray(),
        )!!
        assertTrue(link.onList(unlockedAvailable, true, true, 1_600).writes.isEmpty())
        choice.observe(unlockedAvailable, 1_600, true, macId)
        assertTrue(choice.offered)
        assertTrue(choice.supportsReopenLast)

        // Explicit user tap on Choose App requests a fresh offer opting into reopenLast.
        val req = assertNotNull(choice.request(1_700))
        assertEquals(true, Json.parseObject(req)?.bool("reopenLast"))
        val readyClosed = WindowList.parse(
            """{"macName":"Mac","windows":[],"active":{"none":{}},"scopedWindow":true,"launchID":"launch-1","windowPicker":{"version":1,"state":"ready","offer":"$offerId","page":0,"pageCount":1,"icons":1,"reopenLast":1,"choices":[{"id":"$choiceId","app":"Claude","title":"","kind":"reopen","appID":"$appId","detail":"Closed · Open & share","bundleID":"com.anthropic.claudefordesktop"}]}}""".toByteArray(),
        )!!
        choice.observe(readyClosed, 1_800, true, macId)
        val groups = WindowPicker.groups(choice.choices(1_800))
        val suggested = assertNotNull(RecentSharedApp.suggested(groups, null, page = 0, supportsReopenLast = true))
        assertEquals("Claude", suggested.name)
        assertEquals(WindowPicker.REOPEN_DETAIL, WindowPicker.rowDetail(suggested))

        // Explicit user tap chooses the opaque choice id; relock before grant cancels cleanly.
        val chooseBody = assertNotNull(choice.choose(choiceId, 1_900))
        assertEquals("choose", WindowPicker.readCommand(chooseBody))
        assertTrue(choice.opening)
        val granted = WindowList.parse(
            """{"macName":"Mac","windows":[{"id":77,"title":"Chat","appName":"Claude","bundleID":"com.anthropic.claudefordesktop","width":900,"height":700}],"active":{"window":{"_0":77}},"scopedWindow":true,"launchID":"launch-1","windowPicker":{"version":1,"state":"available","icons":1,"reopenLast":1}}""".toByteArray(),
        )!!
        assertTrue(choice.observe(granted, 2_500, true, macId))
        assertEquals(WindowChoice.Arrival.CONFIRMED, choice.noteStream(granted, macId, 2_500))
        assertEquals("com.anthropic.claudefordesktop", RecentSharedApp.confirmed(granted, paired = true))
        assertTrue(link.busy)
    }

    private fun openLink(): ScreenSignInLink {
        val link = ScreenSignInLink()
        link.begin(locked(token), true, true, 1_000)
        link.onJs("""{"type":"ready"}""", 1_100)
        link.onWire(ScreenSignIn.encode(ScreenSignIn.READY, token)!!, 1_200)
        return link
    }

    private fun send(data: ByteArray) = """{"type":"send","data":"${ScreenSignIn.encodeBase64(data)}"}"""

    private fun input(data: ByteArray) = """{"type":"inputBatch","data":"${ScreenSignIn.encodeBase64(data)}"}"""

    private fun picture() = ScreenSignIn.encode(
        ScreenSignIn.PICTURE, token, byteArrayOf(0xff.toByte(), 0xd8.toByte(), 0xff.toByte(), 0xd9.toByte()),
    )!!

    private fun keyPair(key: Int): ByteArray {
        val packet = byteArrayOf(4, 1, 0, 0, (key shr 24).toByte(), (key shr 16).toByte(), (key shr 8).toByte(), key.toByte())
        val up = packet.copyOf()
        up[1] = 0
        return packet + up
    }

    private fun LinkedBlockingQueue<ByteArray>.takeFlush(): ByteArray =
        checkNotNull(poll(3, TimeUnit.SECONDS)) { "Writer did not flush" }

    private fun interactiveLink(handoff: Boolean = false, firstPicture: Boolean = true,
                                write: (ByteArray) -> Unit = {}): ScreenSignInLink {
        val link = ScreenSignInLink()
        link.begin(locked(token, interactive = true, handoff = handoff), true, true, 1_000)
        link.onJs("""{"type":"ready"}""", 1_100).writes.forEach(write)
        link.onWire(ScreenSignIn.encode(ScreenSignIn.READY, token, "local-account".encodeToByteArray())!!, 1_200)
        link.accountAccepted(link.generation, true)
        if (firstPicture) {
            link.onWire(picture(), 1_300)
            link.viewerAccepted(link.generation, true, 1_400).writes.forEach(write)
        }
        return link
    }

    private fun locked(token: String?, offConsole: Boolean = false, lockedFlag: Boolean = true, launch: String = "launch-1",
                       interactive: Boolean = false, feedback: String? = null, handoff: Boolean = false): WindowList {
        val extra = buildString {
            if (interactive) append(""","screenSignInDisplay":1,"scopedWindow":true""")
            if (lockedFlag) append(""","locked":true""")
            if (offConsole) append(""","offConsole":true""")
            if (token != null) append(""","screenSignIn":"$token"""")
            if (feedback != null) append(""","screenSignInStatus":"$feedback"""")
            if (handoff) append(""","screenSignInHandoff":1""")
            append(""","launchID":"$launch"""")
        }
        return WindowList.parse("""{"macName":"Mac","windows":[],"active":{"none":{}}$extra}""".toByteArray())!!
    }
}
