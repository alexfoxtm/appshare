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
import org.junit.After
import org.junit.Before
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain

/**
 * Offline checks for the Android HEVC slice: kind 0/1 parsing and the
 * ownership, feed, recovery and Surface-release policies the decoder runs.
 * The fixture is a real 64x64 HEVC stream from libx265, so the input is
 * genuine wire-shaped data; this is not a hardware decode and proves no
 * Surface render. The MediaCodec boundary is compiled against the Android SDK
 * but needs a device to run, so the tests exercise the extracted policies
 * instead. The Surface lifecycle cases drive a fake sink, not a view or codec.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class MirrorHevcDecoderTest {
  @Before
  fun setUpMain() {
    Dispatchers.setMain(StandardTestDispatcher())
  }

  @After
  fun resetMain() {
    Dispatchers.resetMain()
  }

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
    // With no keyframe queued the wait makes a delta untakeable, so it is
    // refused at the door instead of filling the bound until it overflows.
    assertEquals(FeedQueue.Offer.DROPPED_WHILE_WAITING, queue.offer(AccessUnit(ByteArray(1), false, 1)))
    assertEquals(FeedQueue.Offer.QUEUED, queue.offer(AccessUnit(ByteArray(6), true, 2)))
    queue.take(0)
    assertFalse(queue.needKeyframe)
    assertEquals(FeedQueue.Offer.QUEUED, queue.offer(AccessUnit(ByteArray(4), false, 3)))
    assertEquals(FeedQueue.Offer.OVERFLOW, queue.offer(AccessUnit(ByteArray(7), false, 4)))
    assertTrue(queue.needKeyframe)
    // One refused at the door, then the queued delta and the overflowing one.
    assertEquals(3, queue.dropped)
    queue.onParameterSets()
    assertEquals(FeedQueue.Offer.QUEUED, queue.offer(AccessUnit(ByteArray(1), true, 5)))
    queue.close()
    assertEquals(FeedQueue.Offer.CLOSED, queue.offer(AccessUnit(ByteArray(1), true, 6)))
    assertTrue(queue.take(0) is FeedQueue.Take.Closed)
  }

  @Test
  fun fullFeedGivesTheFeederOneChanceToCatchUpUntilDrained() {
    lateinit var feed: FeedQueue
    val taken = mutableListOf<Long>()
    fun take() {
      taken += (feed.take(0) as FeedQueue.Take.Frame).unit.presentationUs
    }
    feed = FeedQueue(capacity = 3, byteBudget = 10) { _, _ -> take() }
    fun burst(start: Long) {
      for (pts in start..start + 3) {
        feed.awaitDeltaRoom(1)
        assertEquals(FeedQueue.Offer.QUEUED, feed.offer(AccessUnit(byteArrayOf(1), false, pts)))
      }
      assertEquals(3, feed.queuedBytes)
      assertEquals(0, feed.dropped)
    }

    feed.offer(AccessUnit(byteArrayOf(1), true, 0))
    take()
    burst(1)
    repeat(3) { take() }
    assertEquals((0L..4L).toList(), taken)
    burst(5)
    // A still-full feed cannot buy another wait for each incoming delta.
    feed.awaitDeltaRoom(1)
    assertEquals(FeedQueue.Offer.OVERFLOW, feed.offer(AccessUnit(byteArrayOf(1), false, 9)))
    assertEquals(4, feed.dropped)
    assertTrue(feed.needKeyframe)
  }

  @Test
  fun waitingBurstIsRefusedInsteadOfOverflowingIntoAnotherLoss() {
    // A codec waits for a keyframe and the feeder refuses every delta
    // meanwhile. Queuing them only fills the bound until the next offer is an
    // OVERFLOW, which the decoder turns into another loseSync: a new readiness
    // generation, control consent retirement and recovery ask for a chain
    // that is already recovering. Refusing at the door leaves the wait, the
    // queue and the loss count untouched.
    val byCount = FeedQueue(capacity = 3, byteBudget = 1024)
    assertTrue(byCount.needKeyframe)
    repeat(4) { index ->
      assertEquals(
        FeedQueue.Offer.DROPPED_WHILE_WAITING,
        byCount.offer(AccessUnit(byteArrayOf(1), false, index + 1L)),
      )
      assertEquals("nothing accumulates while the wait is open", 0, byCount.queuedBytes)
      assertTrue(byCount.needKeyframe)
    }
    assertTrue(byCount.take(0) is FeedQueue.Take.Empty)

    // The byte budget is not accumulated either: with spare capacity, five
    // 4-byte deltas never cross a 16-byte budget.
    val byBytes = FeedQueue(capacity = 8, byteBudget = 16)
    repeat(5) { index ->
      assertEquals(
        FeedQueue.Offer.DROPPED_WHILE_WAITING,
        byBytes.offer(AccessUnit(ByteArray(4), false, index + 1L)),
      )
    }
    assertEquals(0, byBytes.queuedBytes)

    // The recovery keyframe is still admitted, clears the wait, and the delta
    // ordered after it is taken normally.
    assertEquals(FeedQueue.Offer.QUEUED, byCount.offer(AccessUnit(byteArrayOf(9), true, 99)))
    assertTrue((byCount.take(0) as FeedQueue.Take.Frame).unit.keyframe)
    assertFalse(byCount.needKeyframe)
    assertEquals(FeedQueue.Offer.QUEUED, byCount.offer(AccessUnit(byteArrayOf(2), false, 100)))
    assertEquals(100L, (byCount.take(0) as FeedQueue.Take.Frame).unit.presentationUs)
  }

  @Test
  fun oversizedKeyframeIsAdmittedAndDeltasStayBounded() {
    // The framing layer admits a whole 32 MiB access unit. A recovery keyframe
    // that size must reach the codec even though the delta budget is smaller,
    // or repeated recovery frames can never restore synchronization.
    val queue = FeedQueue(capacity = 3, byteBudget = 10, keyframeBudget = MirrorHevc.MAX_FRAME_PAYLOAD)
    val oversized = AccessUnit(ByteArray(MirrorHevc.MAX_FRAME_PAYLOAD), true, 1)
    assertEquals(FeedQueue.Offer.QUEUED, queue.offer(oversized))
    val keyframe = queue.take(0) as FeedQueue.Take.Frame
    assertTrue(keyframe.unit.keyframe)
    assertFalse(queue.needKeyframe)
    assertEquals(0, queue.queuedBytes)

    // The delta queue keeps its own bound, including behind an admitted
    // oversized keyframe: the keyframe does not consume the delta budget.
    val bounded = FeedQueue(capacity = 4, byteBudget = 10, keyframeBudget = MirrorHevc.MAX_FRAME_PAYLOAD)
    assertEquals(FeedQueue.Offer.QUEUED, bounded.offer(AccessUnit(ByteArray(16), true, 2)))
    assertEquals(FeedQueue.Offer.QUEUED, bounded.offer(AccessUnit(ByteArray(6), false, 3)))
    assertEquals(FeedQueue.Offer.QUEUED, bounded.offer(AccessUnit(ByteArray(4), false, 4)))
    assertEquals(FeedQueue.Offer.OVERFLOW, bounded.offer(AccessUnit(ByteArray(1), false, 5)))
    assertTrue(bounded.needKeyframe)
  }

  @Test
  fun queuedKeyframeDoesNotConsumeDeltaCapacity() {
    // A recovery keyframe at the head of the feed is not a delta: it keeps its
    // slot so the next delta cannot evict the frame that restores sync.
    val queue = FeedQueue(capacity = 3, byteBudget = 1024)
    assertEquals(FeedQueue.Offer.QUEUED, queue.offer(AccessUnit(byteArrayOf(1), true, 10)))
    for (pts in 11L..13L) {
      assertEquals(FeedQueue.Offer.QUEUED, queue.offer(AccessUnit(byteArrayOf(2), false, pts)))
    }
    // The delta bound still holds: a fourth delta is a broken chain, so it
    // resets the feed to the next keyframe.
    assertEquals(FeedQueue.Offer.OVERFLOW, queue.offer(AccessUnit(byteArrayOf(2), false, 14)))
    assertTrue(queue.needKeyframe)

    // Nothing is reordered or skipped on the admitted path: the keyframe is
    // taken first, then its deltas in order.
    val ordered = FeedQueue(capacity = 3, byteBudget = 1024)
    assertEquals(FeedQueue.Offer.QUEUED, ordered.offer(AccessUnit(byteArrayOf(1), true, 20)))
    assertEquals(FeedQueue.Offer.QUEUED, ordered.offer(AccessUnit(byteArrayOf(2), false, 21)))
    assertEquals(FeedQueue.Offer.QUEUED, ordered.offer(AccessUnit(byteArrayOf(3), false, 22)))
    assertEquals(FeedQueue.Offer.QUEUED, ordered.offer(AccessUnit(byteArrayOf(4), false, 23)))
    val idr = ordered.take(0) as FeedQueue.Take.Frame
    assertTrue(idr.unit.keyframe)
    assertEquals(21L, (ordered.take(0) as FeedQueue.Take.Frame).unit.presentationUs)
    assertEquals(22L, (ordered.take(0) as FeedQueue.Take.Frame).unit.presentationUs)
    assertEquals(23L, (ordered.take(0) as FeedQueue.Take.Frame).unit.presentationUs)
  }

  @Test
  fun codecInputSizingHoldsEveryFramedAccessUnit() {
    // A keyframe may be as large as the framing cap whatever the picture size.
    // The SPS validator caps a picture at the same 32 MiB, so every resolution
    // gets exactly that input size and no admitted unit can use more.
    assertEquals(MirrorHevc.MAX_FRAME_PAYLOAD.toLong(), MirrorHevc.MAX_CODED_PIXELS)
    assertEquals(MirrorHevc.MAX_FRAME_PAYLOAD, MirrorHevcDecoder.maxInputBytes(64, 64))
    assertEquals(MirrorHevc.MAX_FRAME_PAYLOAD, MirrorHevcDecoder.maxInputBytes(7680, 4320))
    assertEquals(MirrorHevc.MAX_FRAME_PAYLOAD, MirrorHevcDecoder.maxInputBytes(16384, 16384))
  }

  @Test
  fun annexBConversionRefusesOutputOverTheGivenLimit() {
    // The limit is decided on the summed size, before the copy: one byte over
    // is refused even though the default framing cap would admit it.
    val units = MirrorHevc.nalUnits(pAccessUnit, 4)!!
    val exact = units.sumOf { MirrorHevc.START_CODE.size + it.length }
    assertNotNull(MirrorHevc.toAnnexB(pAccessUnit, units, exact))
    assertNull(MirrorHevc.toAnnexB(pAccessUnit, units, exact - 1))
    assertNotNull(MirrorHevc.toAnnexB(pAccessUnit, units))
  }

  @Test
  fun oversizedDeltaIsRefusedBeforeTheAnnexBCopy() {
    // The feed admits one keyframe up to the framing cap but keeps deltas
    // bounded at 8 MiB, so a delta over that budget can never be admitted and
    // must be refused before the Annex B copy allocates up to 32 MiB.
    assertEquals(8 shl 20, MirrorHevcDecoder.maxAnnexBBytes(false))
    assertEquals(MirrorHevc.MAX_FRAME_PAYLOAD, MirrorHevcDecoder.maxAnnexBBytes(true))
    val nal = ByteArray((8 shl 20) + 1).also {
      it[0] = 0x02 // TRAIL_R: never an IRAP
      it[1] = 0x01
    }
    val frame = lengthPrefixed(nal)
    val units = MirrorHevc.nalUnits(frame, 4)!!
    assertFalse(MirrorHevc.hasIrap(frame, units))
    assertNull(MirrorHevc.toAnnexB(frame, units, MirrorHevcDecoder.maxAnnexBBytes(false)))
    // A keyframe of the same size stays admissible: recovery may need it.
    assertNotNull(MirrorHevc.toAnnexB(frame, units, MirrorHevcDecoder.maxAnnexBBytes(true)))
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
    assertTrue(ledger.onLoss(1, DecoderLossReason.FEEDER_BACKLOG))
    assertFalse("a frame admitted before the loss must not clear it", ledger.onRendered(100))
    ledger.onInputAdmitted(110, keyframe = false, chain = 1)
    assertFalse("no post-loss keyframe yet", ledger.onRendered(110))
    assertFalse(ledger.onLoss(2, DecoderLossReason.MALFORMED))
    assertEquals(DecoderLossReason.FEEDER_BACKLOG, ledger.firstLoss)
    ledger.onInputAdmitted(120, keyframe = true, chain = 2)
    assertTrue("post-loss chain progress", ledger.onRendered(120))
    assertFalse("a delta before the post-loss keyframe is not progress", ledger.onRendered(110))
    assertNull(ledger.firstLoss)
    assertTrue(ledger.onLoss(3, DecoderLossReason.CODEC_ERROR))
    assertEquals(DecoderLossReason.CODEC_ERROR, ledger.firstLoss)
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
    ledger.onLoss(chain, DecoderLossReason.FEEDER_REJECTION)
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
    assertEquals(FeedQueue.Offer.QUEUED, queue.offer(AccessUnit(ByteArray(4), true, 1)))
    assertEquals(FeedQueue.Offer.QUEUED, queue.offer(AccessUnit(ByteArray(6), false, 2)))
    assertEquals(10, queue.queuedBytes)
    queue.onParameterSets()
    assertEquals(0, queue.queuedBytes)
    assertEquals(FeedQueue.Offer.QUEUED, queue.offer(AccessUnit(ByteArray(4), true, 3)))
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
    requireNotNull(ledger.reserve(attachment)).retain(codec, surface)
    assertTrue(ledger.failed(attachment))
    assertTrue(ledger.any())
    assertSame(codec, ledger.retained(attachment).single().codec)
    assertSame(surface, ledger.retained(attachment).single().surface)
  }

  @Test
  fun releaseLedgerScopesOneAttachmentAndKeepsTheRest() {
    val ledger = ReleaseLedger()
    val first = Any()
    val second = Any()
    val held = requireNotNull(ledger.reserve(first))
    requireNotNull(ledger.reserve(second)).retain(Any(), Any())
    assertTrue(ledger.failed(first))
    held.free()
    assertFalse(ledger.failed(first))
    assertTrue(ledger.failed(second))
    assertTrue(ledger.any())
  }

  @Test
  fun releaseFencesDistinguishAttachmentFromDecoderWide() {
    val ledger = ReleaseLedger()
    val a = Any()
    val b = Any()
    requireNotNull(ledger.reserve(a)).retain("codecA", "surfaceA")
    requireNotNull(ledger.reserve(b)).free()
    assertFalse(ledger.failed(b))
    assertTrue(ledger.any())
    assertTrue(ledger.failed(a))
    requireNotNull(ledger.reserve(b)).retain("codecB", "surfaceB")
    assertTrue(ledger.failed(b))
  }

  @Test
  fun aCleanLaterReleaseDoesNotDropTheEarlierBorrower() {
    val ledger = ReleaseLedger()
    val token = Any()
    val firstCodec = Any()
    requireNotNull(ledger.reserve(token)).retain(firstCodec, "surface")
    requireNotNull(ledger.reserve(token)).free()
    assertTrue(ledger.failed(token))
    assertSame(firstCodec, ledger.retained(token).single().codec)
  }

  @Test
  fun codecCandidateAcquisitionStopsAtBothCapsWithoutDroppingBorrowers() {
    val ledger = ReleaseLedger(capacity = 9)
    val attachment = Any()
    val surface = Any()
    fun refusedCandidate(token: Any, codec: Any) = openDecoderCandidate(
      ledger, token, surface,
      create = { codec },
      configure = { error("fixture refuses configuration") },
      start = { error("unexpected start") },
      release = { error("fixture refuses release") },
    )
    val borrowers = List(8) { Any() }
    borrowers.forEach { assertTrue(refusedCandidate(attachment, it) is DecoderOpen.Refused) }
    assertSame(DecoderOpen.NoSlot, refusedCandidate(attachment, Any()))
    assertEquals(borrowers, ledger.retained(attachment).map { it.codec })

    val other = Any()
    val opened = openDecoderCandidate(ledger, other, surface, { Any() }, {}, {}, {})
      as DecoderOpen.Started
    var creates = 0
    assertSame(DecoderOpen.NoSlot, openDecoderCandidate(
      ledger, Any(), surface, { creates++; Any() }, {}, {}, {},
    ))
    assertEquals(0, creates)
    opened.slot.free()
    assertFalse(ledger.failed(other))
    assertTrue(ledger.any())
  }

  @Test
  fun bridgeKeepsImmutableShareIdentityAndDropsStaleGrantMedia() {
    val sink = FakeMirrorSink()
    var current: String? = "g1"
    val accepted = mutableListOf<Triple<String, Long, Any>>()
    val asks = mutableListOf<String>()
    val bridge = MirrorSinkBridge(
      sink = sink,
      currentGrant = { current },
      accept = { grant, render, sequence -> accepted += Triple(grant, sequence, render.attachment) },
      sendKeyframeRequest = { grant -> asks += grant },
    )
    bridge.reconcile { current }
    assertTrue(bridge.inbound("g1", MirrorWireKind.FRAME, byteArrayOf(1), isKeyframe = true))
    val identity = sink.lastSubmit!!.first
    assertEquals(true, sink.lastSubmit!!.third)
    assertTrue("a recovery keyframe never waits for room", sink.roomAsks.isEmpty())

    current = String("g1".toCharArray())
    bridge.reconcile { current }
    assertTrue(bridge.inbound("g1", MirrorWireKind.FRAME, byteArrayOf(2), isKeyframe = false))
    assertEquals(listOf(identity to 1), sink.roomAsks)
    assertSame(identity, sink.lastSubmit!!.first)

    current = "g2"
    assertFalse(bridge.inbound("g1", MirrorWireKind.FRAME, byteArrayOf(3), isKeyframe = true))
    bridge.reconcile { current }
    assertTrue(bridge.inbound("g2", MirrorWireKind.FRAME, byteArrayOf(4), isKeyframe = false))
    val identity2 = sink.lastSubmit!!.first
    assertFalse(identity2 === identity)

    val size = MirrorGeometry.Size(64.0, 64.0)
    val attachment = Any()
    sink.onRendered!!.deliver(MirrorRendered(identity2, attachment, size, 0) { true })
    assertEquals("g2", accepted.last().first)
    assertSame(attachment, accepted.last().third)
    val sequence = accepted.last().second
    sink.onRendered!!.deliver(MirrorRendered(identity2, Any(), size, 0) { true })
    assertEquals(sequence + 1, accepted.last().second)

    current = "g3"
    bridge.reconcile { current }
    sink.onRendered!!.deliver(MirrorRendered(sink.share!!, Any(), size, 0) { true })
    assertTrue(accepted.last().second > sequence + 1)
    assertEquals("g3", accepted.last().first)
    val afterRotation = accepted.size
    sink.onRendered!!.deliver(MirrorRendered(identity2, attachment, size, 0) { true })
    assertEquals(afterRotation, accepted.size)

    sink.onKeyframeRequest!!.invoke()
    assertEquals(listOf("g3"), asks)
    current = "g4"
    sink.onKeyframeRequest!!.invoke()
    assertEquals(listOf("g3"), asks)
  }

  @Test
  fun decoderReleaseBeforeFrameworkDestructionLeavesTextureToTheFramework() {
    val rig = SurfaceRig()
    assertTrue(rig.lifecycle.onSurfaceAvailable("s1"))
    // A newer handle supersedes s1 and starts its detach.
    assertFalse(rig.lifecycle.onSurfaceAvailable("s2"))
    rig.sink.detachCompletion!!.invoke(true)
    assertEquals(listOf("s1"), rig.surfacesReleased)
    assertTrue("the framework still owns the texture", rig.texturesReleased.isEmpty())
    // Destruction is a separate fact and hands the texture back once.
    assertEquals(MirrorSurfaceLifecycle.Destroyed.RELEASE_TEXTURE, rig.lifecycle.onSurfaceDestroyed("s1"))
    assertTrue(rig.sink.events.contains("attach:s2"))
  }

  @Test
  fun frameworkDestructionBeforeReleaseKeepsTextureUntilDecoderProves() {
    val rig = SurfaceRig()
    rig.lifecycle.onSurfaceAvailable("s1")
    assertEquals(MirrorSurfaceLifecycle.Destroyed.KEPT_PENDING, rig.lifecycle.onSurfaceDestroyed("s1"))
    assertTrue(rig.surfacesReleased.isEmpty())
    val completion = rig.sink.detachCompletion!!
    completion.invoke(true)
    assertEquals(listOf("s1"), rig.surfacesReleased)
    assertEquals(listOf("s1"), rig.texturesReleased)
    // A duplicate late completion releases nothing twice.
    completion.invoke(true)
    assertEquals(listOf("s1"), rig.texturesReleased)
  }

  @Test
  fun duplicateAvailabilityKeepsOneHandle() {
    val rig = SurfaceRig()
    assertTrue(rig.lifecycle.onSurfaceAvailable("s1"))
    assertFalse(rig.lifecycle.onSurfaceAvailable("s1"))
    assertEquals(1, rig.sink.events.count { it == "attach:s1" })
  }

  @Test
  fun destroyedQueuedReplacementIsCancelledNotAttached() {
    val rig = SurfaceRig()
    rig.lifecycle.onSurfaceAvailable("s1")
    rig.lifecycle.onSurfaceDestroyed("s1") // detaching
    assertFalse(rig.lifecycle.onSurfaceAvailable("s2")) // queued, unborrowed

    // Android destroys exactly s2 before the codec finishes with s1.
    assertEquals(MirrorSurfaceLifecycle.Destroyed.RELEASE_TEXTURE, rig.lifecycle.onSurfaceDestroyed("s2"))
    rig.sink.detachCompletion!!.invoke(true)

    assertEquals(listOf("s2", "s1"), rig.surfacesReleased)
    assertFalse("a destroyed queued texture is never attached", rig.sink.events.contains("attach:s2"))
  }

  @Test
  fun supersededOutcomeIsDurableBeforeDestruction() {
    val rig = SurfaceRig()
    rig.lifecycle.onSurfaceAvailable("s1")
    val token = rig.sink.lastToken!!
    rig.ledger.released(token, true)
    assertEquals(listOf("s1"), rig.surfacesReleased)
    assertTrue("a live texture is not released with the Surface", rig.texturesReleased.isEmpty())
    assertEquals(MirrorSurfaceLifecycle.Destroyed.RELEASE_TEXTURE, rig.lifecycle.onSurfaceDestroyed("s1"))
  }

  @Test
  fun supersededOutcomeAfterDestructionReleasesOnce() {
    val rig = SurfaceRig()
    rig.lifecycle.onSurfaceAvailable("s1")
    val token = rig.sink.lastToken!!
    assertEquals(MirrorSurfaceLifecycle.Destroyed.KEPT_PENDING, rig.lifecycle.onSurfaceDestroyed("s1"))
    rig.ledger.released(token, true)
    assertEquals(listOf("s1"), rig.surfacesReleased)
    assertEquals(listOf("s1"), rig.texturesReleased)
  }

  @Test
  fun phantomBorrowIsNeverDetached() {
    val rig = SurfaceRig()
    rig.sink.attachResult = false
    assertFalse(rig.lifecycle.onSurfaceAvailable("s1"))
    assertEquals(MirrorSurfaceLifecycle.Destroyed.RELEASE_TEXTURE, rig.lifecycle.onSurfaceDestroyed("s1"))
    assertFalse(rig.sink.events.contains("detach"))
    assertEquals(listOf("s1"), rig.surfacesReleased)
  }

  @Test
  fun cleanShutdownReleasesTheCurrentSurfaceOnce() {
    val rig = SurfaceRig()
    rig.lifecycle.onSurfaceAvailable("s1")
    val token = rig.sink.lastToken!!
    rig.shutdown()
    rig.completeShutdown(token, attachmentClean = true, decoderClean = true)
    assertEquals(listOf("s1"), rig.surfacesReleased)
    assertFalse(rig.ledger.pending(token))
    assertEquals(listOf(true), rig.terminals)
    rig.shutdown()
    assertEquals(1, rig.sink.events.count { it == "shutdown" })
  }

  @Test
  fun shutdownWithoutLocalBorrowerStillReportsTheDecoderWideResult() {
    val rig = SurfaceRig()
    rig.shutdown()
    assertEquals(1, rig.sink.events.count { it == "shutdown" })
    rig.sink.shutdownCompletion!!.invoke(false)
    assertEquals(listOf(false), rig.terminals)
  }

  @Test
  fun shutdownKeepsHandleOnFailureAndIgnoresLateCallback() {
    val rig = SurfaceRig()
    rig.lifecycle.onSurfaceAvailable("s1")
    val token = rig.sink.lastToken!!
    rig.shutdown()
    rig.completeShutdown(token, attachmentClean = false, decoderClean = false)
    rig.completeShutdown(token, attachmentClean = true, decoderClean = true)
    assertTrue(rig.surfacesReleased.isEmpty())
    assertEquals("s1", rig.ledger.retained(token))
    assertFalse(rig.ledger.pending(token))
    assertEquals(listOf(false), rig.terminals)
  }

  @Test
  fun decoderWideFailureStillReleasesTheCleanCurrentAttachment() {
    val rig = SurfaceRig()
    rig.lifecycle.onSurfaceAvailable("s1")
    val older = rig.sink.lastToken!!
    rig.lifecycle.onSurfaceDestroyed("s1")
    rig.sink.detachCompletion!!.invoke(false)
    assertTrue(rig.lifecycle.onSurfaceAvailable("s2"))
    val current = rig.sink.lastToken!!
    rig.shutdown()
    rig.completeShutdown(current, attachmentClean = true, decoderClean = false)
    assertEquals(listOf("s2"), rig.surfacesReleased)
    assertTrue(rig.texturesReleased.isEmpty())
    assertEquals("s1", rig.ledger.retained(older))
    assertEquals(listOf(false), rig.terminals)
  }

  @Test
  fun shareTokensAreStableAndSeparateFromTheAttachment() {
    val rig = SurfaceRig()
    rig.lifecycle.onSurfaceAvailable("s1")
    var grant = "old"
    val bridge = MirrorSinkBridge(rig.sink, { grant }, accept = { _, _, _ -> })
    bridge.reconcile { grant }
    val first = rig.sink.share
    grant = "new"
    bridge.reconcile { grant }
    val second = rig.sink.share
    assertFalse(first === second)
    assertFalse(rig.sink.lastToken === first || rig.sink.lastToken === second)
    assertEquals(listOf("begin", "end", "begin"), rig.sink.events.filter { it == "begin" || it == "end" })
  }

  private open class FakeMirrorSink : MirrorSink {
    val events = mutableListOf<String>()
    var lastSubmit: Triple<Any, MirrorWireKind, Boolean?>? = null
    val roomAsks = mutableListOf<Pair<Any, Int>>()
    var share: Any? = null
    var shutdownCompletion: ((Boolean) -> Unit)? = null
    override val attachmentLedger = MirrorAttachmentLedger()

    override fun beginShare(share: Any) {
      this.share = share
      events += "begin"
    }

    override fun endShare(share: Any): Boolean {
      if (this.share !== share) return false
      this.share = null
      events += "end"
      return true
    }

    override fun awaitDeltaRoom(share: Any, bytes: Int) {
      roomAsks += share to bytes
    }

    override fun submit(share: Any, kind: MirrorWireKind, payload: ByteArray, keyframe: Boolean?): Boolean {
      lastSubmit = Triple(share, kind, keyframe)
      return true
    }

    override fun shutdown(onReleased: ((Boolean) -> Unit)?): Boolean {
      events += "shutdown"
      shutdownCompletion = onReleased
      return true
    }

    override var onRendered: MirrorRenderObserver? = null
    override var onKeyframeRequest: (() -> Unit)? = null
    override var onTerminalError: ((MirrorDecoderError) -> Unit)? = null
  }

  private class FakeSurfaceSink : FakeMirrorSink(), MirrorSurfaceSink<String> {
    var attachResult = true
    var lastToken: Any? = null
    var detachCompletion: ((Boolean) -> Unit)? = null

    override fun attachSurface(attachment: Any, surface: String): Boolean {
      lastToken = attachment
      events += "attach:$surface"
      return attachResult
    }

    override fun detachSurface(attachment: Any): Boolean {
      events += "detach"
      detachCompletion = { attachmentLedger.released(attachment, it) }
      return true
    }
  }

  private class SurfaceRig {
    val sink = FakeSurfaceSink()
    val ledger = sink.attachmentLedger
    private val binding = MirrorPictureBinding(MirrorSession(), sink)
    val surfacesReleased = mutableListOf<String>()
    val texturesReleased = mutableListOf<String>()
    val terminals = mutableListOf<Boolean>()
    val lifecycle = MirrorSurfaceLifecycle(
      sink = sink,
      ledger = ledger,
      releaseSurface = { surfacesReleased += it },
      releaseTexture = { texturesReleased += it },
      onRetained = { token, surface -> ledger.retain(token, surface) },
    )

    fun shutdown() {
      binding.shutdown { terminals += it }
    }

    // Fake platform reports the current attachment's outcome before its global one.
    fun completeShutdown(token: Any, attachmentClean: Boolean, decoderClean: Boolean) {
      ledger.released(token, attachmentClean)
      sink.shutdownCompletion!!.invoke(decoderClean)
    }
  }

  private fun wire(kind: Int, keyframe: Boolean, payload: ByteArray): ByteArray =
    filledHeader(kind, payload.size, keyframe).also { header ->
      payload.copyInto(header, MirrorStreamMessage.HEADER_LENGTH)
    }

  private fun lengthPrefixed(nal: ByteArray): ByteArray =
    ByteArray(4 + nal.size).also { frame ->
      frame[0] = (nal.size ushr 24).toByte()
      frame[1] = (nal.size ushr 16).toByte()
      frame[2] = (nal.size ushr 8).toByte()
      frame[3] = nal.size.toByte()
      nal.copyInto(frame, 4)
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
