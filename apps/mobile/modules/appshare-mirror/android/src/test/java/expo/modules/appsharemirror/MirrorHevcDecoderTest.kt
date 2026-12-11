package expo.modules.appsharemirror

import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Offline checks for the Android HEVC slice: kind 0/1 parsing and the
 * ownership, feed, recovery and Surface-release policies the decoder runs.
 * The fixture is a real 64x64 HEVC stream from libx265, so the input is
 * genuine wire-shaped data; this is not a hardware decode and proves no
 * Surface render. The MediaCodec boundary is compiled against the Android SDK
 * but needs a device to run, so the tests exercise the extracted policies
 * instead. The Surface lifecycle cases drive a fake sink, not a view or codec.
 */
class MirrorHevcDecoderTest {
  // 64x64, 4-byte length prefixes: VPS, SPS, PPS as kind 0.
  private val kind0 =
      (        "0403001740010c01ffff0408000003009fa800000300001eba024000274201010408000003009fa800000300001ea020" +
        "810596ea4932bc05a020000003002000000303c100074401c172b02240").hex()

  private val idrAccessUnit =
      (        "000002ac2801af78a478473b0d5d1feea49bbdf10a0eb10d1aeb5c7c2155116aa3d255f9b9eedffba3cdd08464a2150c" +
        "61923dcf04751016b66d494056e6dd5e3dfec7a5a9828ed7fffe9361a86f4162856583b27b9c73f3d1295682c4741057" +
        "0cc1de62bc69138d61ef6b3f4979470e1dbe4376397193face940b04039f63b6717902dc53fa735e15e3227ef61bc1a4" +
        "b6eb27ec52f06402966cb22f1f5e735ea4138fb0a225b3e52394b31bd8a14c8324444551475d84a8ae03fa738928193a" +
        "853fba1419dd1a6c1bf779a34f0b5198556c8cd0403a76e4409ac7c448d821ced7f61246e1185d5f4f60db0d0113d133" +
        "5f18967d1f65355ef13ab4d9e52e50924d56cfdab83d361f088ed7afffd32e70b98b54edf2f56df0a7dc84182d2d3094" +
        "9367963bd7e8b4f604a1472f78925f3574cc50380fc2c69d4b83552502be4e826adab4f6fc8c63c916d2f3fe3edf2c7e" +
        "aca010e8a104ef34755a0d562a1c72a42e5ab5d1e34e72e555c54af0babd0837531fd78e00c7831eac7c60d2c8779937" +
        "c57a2de52190a97ae629d4d2fe43a07515d781a7bdc6f7a8b1738792fdf8d0685061f05abeba5d96357d8abeb35ddcad" +
        "6e1e17213fffb0ab2eab93f89cd36c829ebd56fc6e88e980e52dcd76d9d77d548649cdb320c021e5adc7416df6f25817" +
        "97df8f00024d41020b2c8b4db9a8f0f19e8ceb08fcd8762659cdb00cf67d78638d20fafad67ae706bdf8e5b163b54481" +
        "ba5552c86b4d41d7941c24f459827a92403bc2486df604fe668d0676baff0ea78012f0621167ee287eff062afe033c73" +
        "1af2371e734ebbd98133615bb5d91af18ee23c3525665a4aa26fcc43654bc9333bbd498e162cc30f0ee7bf95361f8953" +
        "2e45243a409a56a92186376273faa25feface8b44f57475e95e07ec074a2f65cb2fe6cb23278cf6327ad9e7e42a0e0d1" +
        "e4fa5c721db66b3b653f6b1dba8b5780").hex()

  private val pAccessUnit =
      (        "000000180201d0294be10c6104ae1bc6225360cfc8098b342fddadc0").hex()

  private fun String.hex(): ByteArray =
    chunked(2).map { it.toInt(16).toByte() }.toByteArray()

  @Test
  fun parameterSetsFromKind0ConfigureTheStream() {
    val sets = MirrorHevcParameterSets.decode(kind0)!!
    assertEquals(4, sets.nalLength)
    assertEquals(3, sets.sets.size)
    assertTrue(MirrorHevcParameterSets.decode(kind0)!!.sameAs(sets))
    val sps = sets.sps()!!
    val size = MirrorHevc.spsSize(sps)!!
    assertEquals(64, size.width)
    assertEquals(64, size.height)
    assertEquals(64, size.codedWidth)
    assertEquals(64, size.codedHeight)
    val annexB = sets.annexB()
    assertArrayEquals(MirrorHevc.START_CODE, annexB.copyOfRange(0, 4))
    assertTrue(annexB.size > sps.size)
  }

  @Test
  fun malformedParameterSetsKeepThePreviousStream() {
    assertNull(MirrorHevcParameterSets.decode(ByteArray(0)))
    assertNull(MirrorHevcParameterSets.decode(kind0 + byteArrayOf(0)))
    assertNull(MirrorHevcParameterSets.decode(kind0.copyOf(kind0.size - 1)))
    assertNull(MirrorHevcParameterSets.decode(byteArrayOf(4, 0)))
    assertNull(MirrorHevcParameterSets.decode(kind0.copyOf().also { it[0] = 5 }))
    assertNull(MirrorHevc.spsSize(byteArrayOf(0x42, 0x01, 0x01)))
    // A one-byte set has no second header byte for the codec to parse.
    assertNull(MirrorHevcParameterSets.decode(byteArrayOf(4, 1, 0, 1, 0x40)))
    // temporal_id_plus1 == 0 is not a valid HEVC NAL header.
    assertNull(MirrorHevcParameterSets.decode(byteArrayOf(4, 1, 0, 2, 0x40, 0x00)))
    // An unescaped start code inside the set would split it for the codec.
    assertNull(MirrorHevcParameterSets.decode(byteArrayOf(4, 1, 0, 5, 0x40, 0x01, 0x00, 0x00, 0x01)))
  }

  @Test
  fun nalBoundariesAreValidatedBeforeTheCodecSeesThem() {
    // One-byte NAL: no second header byte.
    assertNull(MirrorHevc.toAnnexB(byteArrayOf(0, 0, 0, 1, 0x26), 4))
    // temporal_id_plus1 == 0.
    assertNull(MirrorHevc.toAnnexB(byteArrayOf(0, 0, 0, 2, 0x26, 0x00), 4))
    // An internal unescaped start code would make the codec split the NAL.
    assertNull(MirrorHevc.toAnnexB(byteArrayOf(0, 0, 0, 5, 0x26, 0x01, 0x00, 0x00, 0x01), 4))
    // A valid two-byte header still converts.
    assertNotNull(MirrorHevc.toAnnexB(byteArrayOf(0, 0, 0, 2, 0x26, 0x01), 4))
    // Every consumer shares those boundaries: no looser in-band inspection.
    val sets = MirrorHevcParameterSets.decode(kind0)!!
    assertTrue(MirrorHevc.untrackedParameterSets(byteArrayOf(0, 0, 0, 1, 0x26), 4, sets))
    assertFalse(MirrorHevc.hasIrap(byteArrayOf(0, 0, 0, 1, 0x26), 4))
  }

  @Test
  fun accessUnitsConvertAndOnlyIrapCountsAsKeyframe() {
    val annexB = MirrorHevc.toAnnexB(idrAccessUnit, 4)!!
    assertArrayEquals(MirrorHevc.START_CODE, annexB.copyOfRange(0, 4))
    assertTrue(MirrorHevc.hasIrap(idrAccessUnit, 4))
    assertFalse(MirrorHevc.hasIrap(pAccessUnit, 4))
    assertNull(MirrorHevc.toAnnexB(idrAccessUnit.copyOf(idrAccessUnit.size - 1), 4))
    assertFalse(MirrorHevc.hasIrap(idrAccessUnit.copyOf(idrAccessUnit.size - 1), 4))
    assertNull(MirrorHevc.toAnnexB(idrAccessUnit, 5))
    // Empty and reserved-IRAP units are refused, not admitted or promoted.
    assertNull(MirrorHevc.toAnnexB(ByteArray(0), 4))
    assertFalse(MirrorHevc.hasIrap(byteArrayOf(0, 0, 0, 2, 0x2D, 0x00), 4)) // NAL type 22
  }

  @Test
  fun wireHeaderCarriesTheAuthoritativeKeyframeBit() {
    val keyframe = MirrorStreamMessage.parse(wire(1, true, idrAccessUnit))!!
    assertEquals(1, keyframe.kind)
    assertTrue(keyframe.keyframe)
    assertArrayEquals(idrAccessUnit, keyframe.payload)
    val delta = MirrorStreamMessage.parse(wire(1, false, pAccessUnit))!!
    assertFalse(delta.keyframe)
    assertArrayEquals(pAccessUnit, delta.payload)
    assertNull(MirrorStreamMessage.parse(wire(1, true, idrAccessUnit).copyOf(idrAccessUnit.size)))
    assertNull(MirrorStreamMessage.parse(ByteArray(13)))
    // Per-kind caps are checked before the payload is copied.
    val overKind0 = MirrorHevc.MAX_OTHER_PAYLOAD + 1
    assertNull(MirrorStreamMessage.parse(filledHeader(0, overKind0)))
    assertNotNull(MirrorStreamMessage.parse(filledHeader(1, overKind0)))
  }

  @Test
  fun retiredFeederCannotStealTheReplacementKeyframe() {
    val retired = FeedQueue(capacity = 3, byteBudget = 1024)
    val entered = CountDownLatch(1)
    val exited = CountDownLatch(1)
    val feeder = Thread {
      entered.countDown()
      while (true) {
        if (retired.take(5_000) is FeedQueue.Take.Closed) break
      }
      exited.countDown()
    }
    feeder.start()
    assertTrue(entered.await(2, TimeUnit.SECONDS))
    retired.close()
    assertTrue("a retired feeder must exit with no traffic", exited.await(2, TimeUnit.SECONDS))
    val replacement = FeedQueue(capacity = 3, byteBudget = 1024)
    assertEquals(FeedQueue.Offer.QUEUED, replacement.offer(AccessUnit(byteArrayOf(1, 2, 3), true, 7)))
    assertEquals(7L, (replacement.take(0) as FeedQueue.Take.Frame).unit.presentationUs)
  }

  @Test
  fun feedBoundsByCountAndBytesAndCloses() {
    val queue = FeedQueue(capacity = 2, byteBudget = 10)
    // A delta is queued like native even while a keyframe is awaited; only the
    // feeder filters it, so an ordered delta behind an admitted IDR survives.
    assertEquals(FeedQueue.Offer.QUEUED, queue.offer(AccessUnit(ByteArray(1), false, 1)))
    assertEquals(FeedQueue.Offer.QUEUED, queue.offer(AccessUnit(ByteArray(6), true, 2)))
    queue.take(0)
    assertFalse(queue.needKeyframe)
    assertEquals(FeedQueue.Offer.QUEUED, queue.offer(AccessUnit(ByteArray(4), false, 3)))
    assertEquals(FeedQueue.Offer.OVERFLOW, queue.offer(AccessUnit(ByteArray(7), false, 4)))
    assertTrue(queue.needKeyframe)
    assertEquals(2, queue.dropped)
    queue.onParameterSets()
    assertEquals(FeedQueue.Offer.QUEUED, queue.offer(AccessUnit(ByteArray(1), true, 5)))
    queue.close()
    assertEquals(FeedQueue.Offer.CLOSED, queue.offer(AccessUnit(ByteArray(1), true, 6)))
    assertTrue(queue.take(0) is FeedQueue.Take.Closed)
  }

  @Test
  fun orderedDeltaBehindAdmittedIdrIsKept() {
    val queue = FeedQueue(capacity = 3, byteBudget = 1024)
    assertEquals(FeedQueue.Offer.QUEUED, queue.offer(AccessUnit(byteArrayOf(1), true, 10)))
    assertEquals(FeedQueue.Offer.QUEUED, queue.offer(AccessUnit(byteArrayOf(2), false, 11)))
    val idr = queue.take(0) as FeedQueue.Take.Frame
    assertTrue(idr.unit.keyframe)
    val delta = queue.take(0) as FeedQueue.Take.Frame
    assertFalse(delta.unit.keyframe)
    assertEquals(11L, delta.unit.presentationUs)
  }

  @Test
  fun preLossFrameCannotClearNewerRecovery() {
    val ledger = RenderLedger(capacity = 4)
    ledger.onInputAdmitted(100, keyframe = true, chain = 0)
    ledger.onLoss(chain = 1)
    assertFalse("a frame admitted before the loss must not clear it", ledger.onRendered(100))
    ledger.onInputAdmitted(110, keyframe = false, chain = 1)
    assertFalse("no post-loss keyframe yet", ledger.onRendered(110))
    ledger.onInputAdmitted(120, keyframe = true, chain = 1)
    assertTrue("post-loss chain progress", ledger.onRendered(120))
    assertFalse("a delta before the post-loss keyframe is not progress", ledger.onRendered(110))
  }

  @Test
  fun keyframeTakenBeforeLossCannotClearTheNewerRecovery() {
    val queue = FeedQueue(capacity = 3, byteBudget = 1024)
    assertEquals(FeedQueue.Offer.QUEUED, queue.offer(AccessUnit(byteArrayOf(1), true, 100)))
    // The feeder polls the keyframe, then a loss bumps the chain before the
    // unit reaches admission (codec backpressure is exactly that window).
    val stale = queue.take(0) as FeedQueue.Take.Frame
    assertEquals(0, stale.chain)
    val chain = queue.onParameterSets()
    assertEquals(1, chain)
    assertTrue("a pre-loss keyframe does not clear the wait", queue.needKeyframe)

    val ledger = RenderLedger(capacity = 4)
    ledger.onLoss(chain)
    ledger.onInputAdmitted(stale.unit.presentationUs, stale.unit.keyframe, stale.chain)
    assertFalse("a pre-loss keyframe must not arm the floor", ledger.onRendered(100))

    // The keyframe from the loss chain clears the wait and the floor.
    assertEquals(FeedQueue.Offer.QUEUED, queue.offer(AccessUnit(byteArrayOf(2), true, 200)))
    val fresh = queue.take(0) as FeedQueue.Take.Frame
    assertEquals(1, fresh.chain)
    assertFalse(queue.needKeyframe)
    ledger.onInputAdmitted(fresh.unit.presentationUs, fresh.unit.keyframe, fresh.chain)
    assertTrue(ledger.onRendered(200))
  }

  @Test
  fun queuedByteAccountingFollowsResetAndTake() {
    val queue = FeedQueue(capacity = 3, byteBudget = 10)
    assertEquals(FeedQueue.Offer.QUEUED, queue.offer(AccessUnit(ByteArray(6), false, 1)))
    assertEquals(6, queue.queuedBytes)
    queue.onParameterSets()
    assertEquals(0, queue.queuedBytes)
    assertEquals(FeedQueue.Offer.QUEUED, queue.offer(AccessUnit(ByteArray(4), true, 2)))
    assertEquals(4, queue.queuedBytes)
    queue.take(0)
    assertEquals(0, queue.queuedBytes)
    assertTrue(queue.queuedBytes <= 10)
  }

  @Test
  fun discardedAdmissionCannotArmTheFloor() {
    val ledger = RenderLedger(capacity = 4)
    ledger.onInputAdmitted(100, keyframe = true, chain = 0)
    ledger.discard(100)
    assertFalse("a unit that never reached the codec cannot acknowledge", ledger.onRendered(100))

    ledger.onInputAdmitted(110, keyframe = true, chain = 0)
    ledger.onInputAdmitted(120, keyframe = false, chain = 0)
    ledger.discard(120)
    assertTrue("discarding a delta leaves the keyframe floor", ledger.onRendered(110))
  }

  @Test
  fun releaseFailureIsCarriedToTheAttachmentFinalFence() {
    val ledger = ReleaseLedger()
    val attachment = Any()
    val codec = Any()
    val surface = Any()
    ledger.record(attachment, codec, surface)
    assertTrue(ledger.failed(attachment))
    assertTrue(ledger.any())
    // The actual codec and Surface stay reachable, not just a token.
    assertSame(codec, ledger.retained(attachment)!!.single().codec)
    assertSame(surface, ledger.retained(attachment)!!.single().surface)
    assertTrue("the final detach must learn about the failed borrower", ledger.consume(attachment))
    assertFalse(ledger.any())
    assertFalse("consumed once", ledger.consume(attachment))
    assertFalse("a clean attachment reports success", ledger.consume(Any()))
  }

  @Test
  fun releaseLedgerScopesOneAttachmentAndKeepsTheRest() {
    val ledger = ReleaseLedger()
    val first = Any()
    val second = Any()
    ledger.record(first, Any(), Any())
    ledger.record(second, Any(), Any())
    assertTrue(ledger.failed(first))
    assertTrue(ledger.consume(first))
    assertTrue("the other attachment's failure survives", ledger.any())
    assertTrue(ledger.failed(second))
  }

  @Test
  fun releaseFencesDistinguishAttachmentFromDecoderWide() {
    val ledger = ReleaseLedger()
    val a = Any()
    val b = Any()
    ledger.record(a, "codecA", "surfaceA")
    // B's own fence is clean even while A is unresolved.
    assertTrue(ledger.settle(b, "codecB", "surfaceB", clean = true, decoderWide = false))
    assertFalse(ledger.failed(b))
    // The decoder-wide fence is not, but it does not blame B.
    assertFalse(ledger.settle(b, "codecB", "surfaceB", clean = true, decoderWide = true))
    assertFalse(ledger.failed(b))
    assertTrue(ledger.failed(a))
    // A dirty B release records B itself.
    assertFalse(ledger.settle(b, "codecB", "surfaceB", clean = false, decoderWide = false))
    assertTrue(ledger.failed(b))
  }

  @Test
  fun aCleanLaterReleaseDoesNotDropTheEarlierBorrower() {
    val ledger = ReleaseLedger()
    val token = Any()
    val firstCodec = Any()
    ledger.record(token, firstCodec, "surface")
    assertFalse(ledger.settle(token, "laterCodec", "surface", clean = true, decoderWide = false))
    val kept = ledger.retained(token)!!
    assertEquals(1, kept.size)
    assertSame("the earlier unresolved borrower is still the one kept", firstCodec, kept.single().codec)
  }

  @Test
  fun releaseLedgerStaysConservativeAtItsCap() {
    val ledger = ReleaseLedger(capacity = 2)
    val first = Any()
    ledger.record(first, Any(), Any())
    ledger.record(Any(), Any(), Any())
    ledger.record(Any(), Any(), Any())
    // The oldest retained pair was dropped, so no fence may claim success.
    assertTrue(ledger.any())
    assertTrue(ledger.failed(first))
    assertFalse(ledger.settle(Any(), null, null, clean = true, decoderWide = false))
  }

  @Test
  fun renderLedgerIsBoundedWhenCallbacksNeverArrive() {
    val ledger = RenderLedger(capacity = 2)
    ledger.onInputAdmitted(1, keyframe = true, chain = 0)
    ledger.onInputAdmitted(2, keyframe = false, chain = 0)
    ledger.onInputAdmitted(3, keyframe = false, chain = 0)
    assertEquals(2, ledger.tracked())
    assertEquals(1, ledger.droppedUnacked)
    assertFalse("an evicted pts cannot clear recovery", ledger.onRendered(1))
  }

  @Test
  fun driverOrdersCompletionBehindHeldConfigureAndReportsShutdown() {
    val lane = DriverLane()
    val started = CountDownLatch(1)
    val held = CountDownLatch(1)
    val done = CountDownLatch(1)
    assertTrue(lane.execute {
      started.countDown()
      held.await(5, TimeUnit.SECONDS)
    })
    assertTrue(started.await(2, TimeUnit.SECONDS))
    assertTrue(lane.execute { done.countDown() })
    assertFalse(
      "a detach completion must not overtake a held configure",
      done.await(200, TimeUnit.MILLISECONDS),
    )
    held.countDown()
    assertTrue(done.await(2, TimeUnit.SECONDS))
    lane.shutdown()
    assertTrue(lane.awaitTermination(2_000))
    assertTrue(lane.isShutdown())
    assertFalse("nothing is promised after shutdown", lane.execute { })
  }

  @Test
  fun lateDetachAndStaleShareCannotClearTheNewOwner() {
    val tokens = OwnerTokens()
    val first = Any()
    val second = Any()
    assertTrue(tokens.attachSurface(first))
    // A new token always wins, even when Android hands back the same Surface
    // object: identity is the token, never Surface equality.
    assertTrue(tokens.attachSurface(second))
    assertFalse(tokens.detachSurface(first))
    assertTrue(tokens.isSurface(second))
    assertTrue(tokens.detachSurface(second))

    tokens.beginShare(first)
    tokens.beginShare(second)
    assertFalse(tokens.endShare(first))
    assertTrue(tokens.isShare(second))
    // A delayed terminal callback carries the epoch it was produced under:
    // any replacement configuration makes it stale.
    val stale = tokens.epoch
    tokens.bumpEpoch()
    assertFalse(tokens.isEpoch(stale))
    assertTrue(tokens.isEpoch(tokens.epoch))
    assertTrue(tokens.endShare(second))
    assertFalse(tokens.isShare(first))
  }

  @Test
  fun recoveryPolicyBacksOffDeterministically() {
    val policy = RecoveryPolicy(minIntervalMs = 1_000, initialDelayMs = 2_000, maxDelayMs = 32_000)
    assertEquals(250L, policy.onLoss(0, 250))
    assertNull(policy.onLoss(100, 250)) // one interruption, never reset by another loss
    assertFalse(policy.take(249))
    val asks = mutableListOf<Long>()
    var now = 250L
    assertTrue(policy.take(now))
    asks += now
    repeat(6) {
      val due = policy.nextAskAt()
      assertTrue(due > now)
      now = due
      assertTrue(policy.take(now))
      asks += now
    }
    assertEquals(listOf(250L, 2_250L, 6_250L, 14_250L, 30_250L, 62_250L, 94_250L), asks)
    policy.onKeyframe()
    assertFalse(policy.waiting)

    // A rendered frame resets the backoff: the next loss starts at the grace
    // deadline and the first retry is the initial 2 s, not the capped 32 s.
    val reset = RecoveryPolicy()
    reset.onLoss(0, 0)
    assertTrue(reset.take(0))
    reset.onKeyframe()
    assertEquals(1_000L, reset.onLoss(1_000, 0))
    assertTrue(reset.take(1_000))
    assertEquals(3_000L, reset.nextAskAt())
  }

  @Test
  fun outputSizeValidationWidensBeforeItCaps() {
    assertEquals(MirrorGeometry.Size(64.0, 64.0), validatedOutputSize(64, 64, null, null, null, null))
    assertEquals(MirrorGeometry.Size(64.0, 64.0), validatedOutputSize(64, 64, 0, 63, 0, 63))
    // Int subtraction would wrap to a small positive width here.
    assertNull(validatedOutputSize(64, 64, -1, Int.MAX_VALUE, 0, 63))
    assertNull(validatedOutputSize(64, 64, 10, 9, 0, 63)) // unordered
    assertNull(validatedOutputSize(64, 64, 0, 64, 0, 63)) // right outside coded
    assertNull(validatedOutputSize(64, 64, 0, 63, 0, null)) // partial crop
    assertNull(validatedOutputSize(8192, 8192, null, null, null, null)) // area cap
    assertNull(validatedOutputSize(0, 64, null, null, null, null))
    assertNull(validatedOutputSize(null, null, 0, 1, 0, 1)) // crop with no coded size
  }

  @Test
  fun surfaceReleaseIsDelayedAndReplacementWaits() {
    val rig = SurfaceRig()
    assertTrue(rig.lifecycle.onSurfaceAvailable("s1"))
    assertEquals(MirrorSurfaceLifecycle.Destroyed.KEPT_PENDING, rig.lifecycle.onSurfaceDestroyed("s1"))
    assertTrue("no release on the UI thread", rig.released.isEmpty())

    // A new handle during the detach waits for it, never attaches over it.
    assertFalse(rig.lifecycle.onSurfaceAvailable("s2"))
    assertFalse(rig.sink.events.contains("attach:s2"))

    rig.sink.detachCompletion!!.invoke(true)
    assertTrue("nothing releases before the posted completion", rig.released.isEmpty())
    rig.runPosted()
    assertEquals(listOf("s1"), rig.released)
    assertTrue(rig.sink.events.contains("attach:s2"))
  }

  @Test
  fun destroyedQueuedReplacementIsCancelledNotAttached() {
    val rig = SurfaceRig()
    rig.lifecycle.onSurfaceAvailable("s1")
    rig.lifecycle.onSurfaceDestroyed("s1") // detaching
    assertFalse(rig.lifecycle.onSurfaceAvailable("s2")) // queued, unborrowed

    // Android destroys exactly s2 before the codec finishes with s1.
    assertEquals(MirrorSurfaceLifecycle.Destroyed.RELEASED, rig.lifecycle.onSurfaceDestroyed("s2"))
    rig.sink.detachCompletion!!.invoke(true)
    rig.runPosted()

    assertEquals(listOf("s2", "s1"), rig.released)
    assertFalse("a destroyed queued texture is never attached", rig.sink.events.contains("attach:s2"))
  }

  @Test
  fun secondDestroyWhileDetachingKeepsTheBorrowedOne() {
    val rig = SurfaceRig()
    rig.lifecycle.onSurfaceAvailable("s1")
    rig.lifecycle.onSurfaceDestroyed("s1")
    val detaches = rig.sink.events.count { it == "detach" }
    assertEquals(MirrorSurfaceLifecycle.Destroyed.KEPT_PENDING, rig.lifecycle.onSurfaceDestroyed("s1"))
    assertEquals(detaches, rig.sink.events.count { it == "detach" })
    assertTrue(rig.released.isEmpty())
  }

  @Test
  fun refusedDetachKeepsTheSurfaceAndPromisesNoCompletion() {
    val rig = SurfaceRig()
    rig.sink.detachScheduled = false
    rig.lifecycle.onSurfaceAvailable("s1")
    assertEquals(MirrorSurfaceLifecycle.Destroyed.KEPT_UNRESOLVED, rig.lifecycle.onSurfaceDestroyed("s1"))
    assertNull(rig.sink.detachCompletion)
    assertTrue(rig.released.isEmpty())

    // A later attempt can still be scheduled and release.
    rig.sink.detachScheduled = true
    assertEquals(MirrorSurfaceLifecycle.Destroyed.KEPT_PENDING, rig.lifecycle.onSurfaceDestroyed("s1"))
    rig.sink.detachCompletion!!.invoke(true)
    rig.runPosted()
    assertEquals(listOf("s1"), rig.released)
  }

  @Test
  fun failedReleaseMarksLostAndNextAttachmentProceeds() {
    val rig = SurfaceRig()
    rig.lifecycle.onSurfaceAvailable("s1")
    rig.lifecycle.onSurfaceDestroyed("s1")
    val firstCompletion = rig.sink.detachCompletion!!
    firstCompletion.invoke(false)
    rig.runPosted()
    assertTrue("a failed release must not free the handle", rig.released.isEmpty())

    // The lost attachment does not park the next one forever.
    assertTrue(rig.lifecycle.onSurfaceAvailable("s2"))
    assertTrue(rig.sink.events.contains("attach:s2"))

    // A late, proven success for the lost attachment finally frees s1.
    firstCompletion.invoke(true)
    rig.runPosted()
    assertEquals(listOf("s1"), rig.released)
  }

  @Test
  fun shutdownRunsOnceAndKeepsTheSurfaceOnDecoderWideFailure() {
    val failed = SurfaceRig()
    failed.lifecycle.onSurfaceAvailable("s1")
    failed.lifecycle.shutdown()
    assertEquals(1, failed.sink.events.count { it == "shutdown" })
    failed.sink.shutdownCompletion!!.invoke(false)
    failed.runPosted()
    assertTrue("an unresolved borrower keeps the handle", failed.released.isEmpty())
    failed.lifecycle.shutdown()
    assertEquals(1, failed.sink.events.count { it == "shutdown" })

    val clean = SurfaceRig()
    clean.lifecycle.onSurfaceAvailable("s1")
    clean.lifecycle.shutdown()
    clean.sink.shutdownCompletion!!.invoke(true)
    clean.runPosted()
    assertEquals(listOf("s1"), clean.released)
  }

  @Test
  fun shareTokensAreStableAndSeparateFromTheAttachment() {
    val rig = SurfaceRig()
    rig.lifecycle.onSurfaceAvailable("s1")
    val first = rig.lifecycle.beginShare()
    val second = rig.lifecycle.beginShare()
    assertFalse("a late old end does nothing", rig.lifecycle.endShare(first))
    assertTrue(rig.lifecycle.endShare(second))
    assertFalse(rig.lifecycle.endShare(second))
    assertEquals(listOf("begin", "end", "begin", "end"), rig.sink.events.filter { it == "begin" || it == "end" })
    val attachment = rig.sink.lastAttachment
    assertNotNull(attachment)
    assertFalse(attachment === first || attachment === second)
  }

  @Test
  fun bridgeBindsOneTokenPerGrantAndAcceptsOnlyCurrentRenders() {
    val sink = FakeMirrorSink()
    var current: String? = "g1"
    val accepted = mutableListOf<Triple<String, Long, MirrorGeometry.Size>>()
    val asks = mutableListOf<String>()
    val bridge = MirrorSinkBridge(
      sink = sink,
      currentGrant = { current },
      accept = { grant, sequence, size -> accepted += Triple(grant, sequence, size) },
      sendKeyframeRequest = { grant -> asks += grant },
    )
    assertTrue(bridge.onGrant("g1"))
    assertTrue(bridge.inbound(MirrorWireKind.FRAME, byteArrayOf(1), isKeyframe = true))
    val token = sink.lastSubmit!!.first
    assertEquals(true, sink.lastSubmit!!.third)

    // An equal grant keeps the same decoder-visible token object.
    assertTrue(bridge.onGrant(String("g1".toCharArray())))
    assertTrue(bridge.inbound(MirrorWireKind.FRAME, byteArrayOf(2), isKeyframe = false))
    assertSame(token, sink.lastSubmit!!.first)
    assertEquals(false, sink.lastSubmit!!.third)

    val firstCallback = sink.onFirstFrame!!
    firstCallback.invoke(MirrorGeometry.Size(64.0, 64.0))
    assertEquals(listOf(Triple("g1", 1L, MirrorGeometry.Size(64.0, 64.0))), accepted)
    sink.onPictureSizeChanged!!.invoke(MirrorGeometry.Size(32.0, 32.0))
    assertEquals(2L, accepted.last().second)

    // Replacement: the old callback and the old grant never replay.
    current = "g2"
    assertTrue(bridge.onGrant("g2"))
    firstCallback.invoke(MirrorGeometry.Size(16.0, 16.0))
    assertEquals(2, accepted.size)
    sink.onFirstFrame!!.invoke(MirrorGeometry.Size(64.0, 64.0))
    assertEquals("g2", accepted.last().first)
    assertEquals(1L, accepted.last().second)

    // Kind 44 asks only for the grant the session still owns.
    sink.onKeyframeRequest!!.invoke()
    assertEquals(listOf("g2"), asks)
    current = "g3"
    sink.onKeyframeRequest!!.invoke()
    assertEquals(listOf("g2"), asks)

    bridge.close()
    assertNull(sink.onFirstFrame)
    assertFalse(bridge.inbound(MirrorWireKind.FRAME, byteArrayOf(3), isKeyframe = true))
  }

  private class FakeMirrorSink : MirrorSink {
    val events = mutableListOf<String>()
    var lastSubmit: Triple<Any, MirrorWireKind, Boolean?>? = null

    override fun beginShare(share: Any) {
      events += "begin"
    }

    override fun endShare(share: Any): Boolean {
      events += "end"
      return true
    }

    override fun submit(share: Any, kind: MirrorWireKind, payload: ByteArray, keyframe: Boolean?): Boolean {
      lastSubmit = Triple(share, kind, keyframe)
      return true
    }

    override var onFirstFrame: ((MirrorGeometry.Size) -> Unit)? = null
    override var onPictureSizeChanged: ((MirrorGeometry.Size) -> Unit)? = null
    override var onKeyframeRequest: (() -> Unit)? = null
    override var onTerminalError: ((MirrorDecoderError) -> Unit)? = null
  }

  private class FakeSurfaceSink : MirrorSurfaceSink<String> {
    val events = mutableListOf<String>()
    var lastAttachment: Any? = null
    var detachScheduled = true
    var detachCompletion: ((Boolean) -> Unit)? = null
    var shutdownScheduled = true
    var shutdownCompletion: ((Boolean) -> Unit)? = null

    override fun beginShare(share: Any) {
      events += "begin"
    }

    override fun endShare(share: Any): Boolean {
      events += "end"
      return true
    }

    override fun attachSurface(attachment: Any, surface: String): Boolean {
      lastAttachment = attachment
      events += "attach:$surface"
      return true
    }

    override fun detachSurface(attachment: Any, onDetached: ((Boolean) -> Unit)?): Boolean {
      events += "detach"
      if (!detachScheduled) return false
      detachCompletion = onDetached
      return true
    }

    override fun shutdown(onReleased: ((Boolean) -> Unit)?): Boolean {
      events += "shutdown"
      if (!shutdownScheduled) return false
      shutdownCompletion = onReleased
      return true
    }
  }

  private class SurfaceRig {
    val sink = FakeSurfaceSink()
    val posted = ArrayDeque<Runnable>()
    val released = mutableListOf<String>()
    val lifecycle = MirrorSurfaceLifecycle(sink, { released += it }, { posted += it })

    fun runPosted() {
      while (posted.isNotEmpty()) posted.removeFirst().run()
    }
  }

  private fun wire(kind: Int, keyframe: Boolean, payload: ByteArray): ByteArray =
    filledHeader(kind, payload.size, keyframe).also { header ->
      payload.copyInto(header, MirrorStreamMessage.HEADER_LENGTH)
    }

  private fun filledHeader(kind: Int, payloadSize: Int, keyframe: Boolean = false): ByteArray {
    val out = ByteArray(MirrorStreamMessage.HEADER_LENGTH + payloadSize)
    out[0] = kind.toByte()
    out[9] = if (keyframe) 1 else 0
    out[10] = (payloadSize ushr 24).toByte()
    out[11] = (payloadSize ushr 16).toByte()
    out[12] = (payloadSize ushr 8).toByte()
    out[13] = payloadSize.toByte()
    return out
  }
}
