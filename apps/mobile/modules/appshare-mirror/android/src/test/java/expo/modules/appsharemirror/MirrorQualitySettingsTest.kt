package expo.modules.appsharemirror

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.MainCoroutineDispatcher
import kotlinx.coroutines.async
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.coroutines.CoroutineContext

/**
 * Quality selection over the real session: the Mac's kind 16 state, one
 * kind 17 change on the existing link, and its readback. No connection is
 * real and no share is started.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class MirrorQualitySettingsTest {
  @Test
  fun pickIsSentOnTheExistingLinkAndConfirmedByTheAnswer() = runTest {
    Dispatchers.setMain(FixtureMain(StandardTestDispatcher(testScheduler)))
    try {
      val rig = Rig()
      val link = rig.connect()
      val seen = mutableListOf<MirrorHostSettings>()
      rig.session.onHostSettings = { seen += it }
      link.settings(settings(15_000_000))

      assertEquals(15_000_000, rig.session.hostSettings?.bitrate)
      assertEquals(2.0, rig.session.hostSettings?.captureScale)
      assertNull(rig.session.qualityPinnedBitrate)
      assertEquals(1, seen.size)

      val changing = async { rig.session.changeQuality(25_000_000) }
      runCurrent()
      val change = link.sent.last()
      assertEquals(MirrorWireKind.CHANGE_SETTINGS, change.first)
      val payload = JSONObject(change.second!!.toString(Charsets.UTF_8))
      assertEquals(25_000_000, payload.getInt("bitrate"))
      assertEquals(setOf("token", "bitrate"), payload.keys().asSequence().toSet())
      assertEquals(25_000_000, rig.session.qualityPendingBitrate)
      assertFalse(changing.isCompleted)
      // Only the bitrate: no share, display or resolution request rides along.
      assertEquals(listOf(MirrorWireKind.CHANGE_SETTINGS), link.writes.toList())
      assertEquals(2.0, rig.session.hostSettings?.captureScale)

      link.settings(settings(25_000_000, answering = payload.getInt("token")))
      val answer = changing.await()
      assertTrue(answer.applied)
      assertEquals(25_000_000, answer.settings.bitrate)
      assertEquals(25_000_000, rig.session.qualityPinnedBitrate)
      assertNull(rig.session.qualityPendingBitrate)
      assertEquals(2.0, rig.session.hostSettings?.captureScale)
      rig.session.disconnect()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun anAnswerWithAnotherTokenDoesNotSettleTheWaitingChange() = runTest {
    Dispatchers.setMain(FixtureMain(StandardTestDispatcher(testScheduler)))
    try {
      val rig = Rig()
      val link = rig.connect()
      link.settings(settings(15_000_000))
      val changing = async { rig.session.changeQuality(25_000_000) }
      runCurrent()
      val token = JSONObject(link.sent.last().second!!.toString(Charsets.UTF_8)).getInt("token")

      // A kind 16 carrying another token is a plain update (or an older
      // change's answer): it moves the Mac's value but settles nothing.
      link.settings(settings(40_000_000, answering = token + 1))
      runCurrent()
      assertFalse(changing.isCompleted)
      assertEquals(25_000_000, rig.session.qualityPendingBitrate)
      assertEquals(40_000_000, rig.session.hostSettings?.bitrate)

      // Only the waiting change's own answer resolves it.
      link.settings(settings(25_000_000, answering = token))
      val answer = changing.await()
      assertTrue(answer.applied)
      assertEquals(25_000_000, rig.session.qualityPinnedBitrate)
      assertNull(rig.session.qualityPendingBitrate)
      rig.session.disconnect()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun refusedPresetKeepsThePreviousWorkingValue() = runTest {
    Dispatchers.setMain(FixtureMain(StandardTestDispatcher(testScheduler)))
    try {
      val rig = Rig()
      val link = rig.connect()
      link.settings(settings(15_000_000))
      val changing = async { rig.session.changeQuality(150_000_000) }
      runCurrent()
      val token = JSONObject(link.sent.last().second!!.toString(Charsets.UTF_8)).getInt("token")
      // An older Mac refuses the newer preset and answers with the value it kept.
      link.settings(settings(15_000_000, answering = token))
      val answer = changing.await()
      assertFalse(answer.applied)
      assertEquals(15_000_000, answer.settings.bitrate)
      assertEquals(15_000_000, rig.session.hostSettings?.bitrate)
      assertNull(rig.session.qualityPinnedBitrate)
      rig.session.disconnect()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun selectingTheAlreadyRunningValuePinsNothingSoAutoLeavesTheMacsNewerChoice() = runTest {
    Dispatchers.setMain(FixtureMain(StandardTestDispatcher(testScheduler)))
    try {
      val rig = Rig()
      val link = rig.connect()
      link.settings(settings(8_000_000))
      // The Mac's own user moved it after this connection started.
      link.settings(settings(25_000_000))

      val noop = rig.session.changeQuality(25_000_000)
      assertTrue(noop.applied)
      assertEquals(25_000_000, noop.settings.bitrate)
      assertEquals(emptyList<MirrorWireKind>(), link.attempts)
      assertNull(rig.session.qualityPinnedBitrate)

      // Nothing was overridden, so Auto has nothing of its own to undo and
      // must not send the stale 8 this connection found.
      val automatic = rig.session.changeQuality(null)
      assertTrue(automatic.applied)
      assertEquals(emptyList<MirrorWireKind>(), link.attempts)
      assertNull(rig.session.qualityPinnedBitrate)
      assertEquals(25_000_000, rig.session.hostSettings?.bitrate)
      rig.session.disconnect()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun autoRestoresTheValueBeforeTheChangeAndWaitsForItsOwnAnswer() = runTest {
    Dispatchers.setMain(FixtureMain(StandardTestDispatcher(testScheduler)))
    try {
      val rig = Rig()
      val link = rig.connect()
      link.settings(settings(8_000_000))
      val pinning = async { rig.session.changeQuality(25_000_000) }
      runCurrent()
      link.settings(settings(25_000_000, answering = token(link)))
      pinning.await()
      assertEquals(25_000_000, rig.session.qualityPinnedBitrate)

      val automatic = async { rig.session.changeQuality(null) }
      runCurrent()
      val restore = JSONObject(link.sent.last().second!!.toString(Charsets.UTF_8))
      assertEquals(8_000_000, restore.getInt("bitrate"))
      assertEquals(8_000_000, rig.session.qualityPendingBitrate)
      assertFalse(automatic.isCompleted)
      // The pin stands until the Mac answers the restore itself.
      assertEquals(25_000_000, rig.session.qualityPinnedBitrate)

      link.settings(settings(8_000_000, answering = restore.getInt("token")))
      val answer = automatic.await()
      assertTrue(answer.applied)
      assertEquals(8_000_000, answer.settings.bitrate)
      assertNull(rig.session.qualityPinnedBitrate)
      assertNull(rig.session.qualityPendingBitrate)
      rig.session.disconnect()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun aHostBitrateUpdateBeforeTheAutoWriteCancelsTheStaleRestore() = runTest {
    Dispatchers.setMain(FixtureMain(StandardTestDispatcher(testScheduler)))
    try {
      val rig = Rig()
      val link = rig.connect()
      link.settings(settings(8_000_000))
      val pinning = async { rig.session.changeQuality(25_000_000) }
      runCurrent()
      link.settings(settings(25_000_000, answering = token(link)))
      pinning.await()
      assertEquals(25_000_000, rig.session.qualityPinnedBitrate)

      // Hold the restore inside the writer, after its first admission and
      // before the commit authorization that precedes the bytes.
      val hold = CompletableDeferred<Unit>()
      link.writeHold = hold
      val automatic = async { runCatching { rig.session.changeQuality(null) } }
      runCurrent()
      assertEquals(MirrorWireKind.CHANGE_SETTINGS, link.attempts.last())
      assertFalse(automatic.isCompleted)

      // The Mac's user moves the bitrate while the restore is queued.
      link.settings(settings(40_000_000))
      hold.complete(Unit)
      runCurrent()

      val failure = automatic.await().exceptionOrNull()
      assertEquals("cancelled", (failure as MirrorModuleError).code)
      assertNull(rig.session.qualityPendingBitrate)
      assertNull(rig.session.qualityPinnedBitrate)
      assertEquals(40_000_000, rig.session.hostSettings?.bitrate)
      // Only the pin's own change ever reached the wire.
      assertEquals(listOf(MirrorWireKind.CHANGE_SETTINGS), link.writes.toList())
      rig.session.disconnect()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun aDomainChangeBeforeTheAutoWriteCancelsTheStaleRestore() = runTest {
    Dispatchers.setMain(FixtureMain(StandardTestDispatcher(testScheduler)))
    try {
      val rig = Rig()
      val link = rig.connect()
      link.settings(settings(8_000_000))
      val pinning = async { rig.session.changeQuality(25_000_000) }
      runCurrent()
      link.settings(settings(25_000_000, answering = token(link)))
      pinning.await()
      assertEquals(25_000_000, rig.session.qualityPinnedBitrate)

      val hold = CompletableDeferred<Unit>()
      link.writeHold = hold
      val automatic = async { runCatching { rig.session.changeQuality(null) } }
      runCurrent()
      assertEquals(MirrorWireKind.CHANGE_SETTINGS, link.attempts.last())
      assertFalse(automatic.isCompleted)

      // Same bitrate, but the connection now sets the away quality.
      link.settings(settings(25_000_000, away = true))
      hold.complete(Unit)
      runCurrent()

      val failure = automatic.await().exceptionOrNull()
      assertEquals("cancelled", (failure as MirrorModuleError).code)
      assertNull(rig.session.qualityPendingBitrate)
      assertNull(rig.session.qualityPinnedBitrate)
      assertTrue(rig.session.hostSettings?.away?.thisConnectionAway == true)
      assertEquals(listOf(MirrorWireKind.CHANGE_SETTINGS), link.writes.toList())
      rig.session.disconnect()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun aSameValueHostUpdateDoesNotCancelTheQueuedAutoWrite() = runTest {
    Dispatchers.setMain(FixtureMain(StandardTestDispatcher(testScheduler)))
    try {
      val rig = Rig()
      val link = rig.connect()
      link.settings(settings(8_000_000))
      val pinning = async { rig.session.changeQuality(25_000_000) }
      runCurrent()
      link.settings(settings(25_000_000, answering = token(link)))
      pinning.await()

      val hold = CompletableDeferred<Unit>()
      link.writeHold = hold
      val automatic = async { rig.session.changeQuality(null) }
      runCurrent()
      assertEquals(MirrorWireKind.CHANGE_SETTINGS, link.attempts.last())
      assertFalse(automatic.isCompleted)

      // A plain update that moves neither the value nor the domain keeps the
      // pin's ownership: the restore is still the undo of this device's change.
      link.settings(settings(25_000_000))
      hold.complete(Unit)
      runCurrent()
      assertFalse(automatic.isCompleted)
      val restore = JSONObject(link.sent.last().second!!.toString(Charsets.UTF_8))
      assertEquals(8_000_000, restore.getInt("bitrate"))
      link.settings(settings(8_000_000, answering = restore.getInt("token")))
      assertTrue(automatic.await().applied)
      assertNull(rig.session.qualityPinnedBitrate)
      rig.session.disconnect()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun aHostUpdateAfterTheChangeRetiresThePinSoAutoWritesNothing() = runTest {
    Dispatchers.setMain(FixtureMain(StandardTestDispatcher(testScheduler)))
    try {
      val rig = Rig()
      val link = rig.connect()
      link.settings(settings(8_000_000))
      val pinning = async { rig.session.changeQuality(25_000_000) }
      runCurrent()
      link.settings(settings(25_000_000, answering = token(link)))
      pinning.await()
      assertEquals(25_000_000, rig.session.qualityPinnedBitrate)

      // The Mac's user picks another value: the pin no longer names what runs.
      link.settings(settings(40_000_000))
      assertNull(rig.session.qualityPinnedBitrate)
      val writes = link.attempts.size
      val automatic = rig.session.changeQuality(null)
      assertTrue(automatic.applied)
      assertEquals(writes, link.attempts.size)
      assertNull(rig.session.qualityPinnedBitrate)
      assertEquals(40_000_000, rig.session.hostSettings?.bitrate)
      rig.session.disconnect()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun aHomeOrAwayDomainChangeRetiresThePin() = runTest {
    Dispatchers.setMain(FixtureMain(StandardTestDispatcher(testScheduler)))
    try {
      val rig = Rig()
      val link = rig.connect()
      link.settings(settings(8_000_000))
      val pinning = async { rig.session.changeQuality(25_000_000) }
      runCurrent()
      link.settings(settings(25_000_000, answering = token(link)))
      pinning.await()
      assertEquals(25_000_000, rig.session.qualityPinnedBitrate)

      // Same bitrate, but the connection now sets the away quality.
      link.settings(settings(25_000_000, away = true))
      assertNull(rig.session.qualityPinnedBitrate)
      val writes = link.attempts.size
      val automatic = rig.session.changeQuality(null)
      assertTrue(automatic.applied)
      assertEquals(writes, link.attempts.size)
      assertNull(rig.session.qualityPinnedBitrate)
      rig.session.disconnect()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun aRefusalKeepsThePreviousPreset() = runTest {
    Dispatchers.setMain(FixtureMain(StandardTestDispatcher(testScheduler)))
    try {
      val rig = Rig()
      val link = rig.connect()
      link.settings(settings(8_000_000))
      val pinning = async { rig.session.changeQuality(25_000_000) }
      runCurrent()
      link.settings(settings(25_000_000, answering = token(link)))
      pinning.await()
      assertEquals(25_000_000, rig.session.qualityPinnedBitrate)

      val changing = async { rig.session.changeQuality(40_000_000) }
      runCurrent()
      val refusal = JSONObject(link.sent.last().second!!.toString(Charsets.UTF_8)).getInt("token")
      link.settings(settings(25_000_000, answering = refusal))
      val answer = changing.await()
      assertFalse(answer.applied)
      assertEquals(25_000_000, answer.settings.bitrate)
      assertEquals(25_000_000, rig.session.qualityPinnedBitrate)

      // The kept preset is still the one Auto can undo.
      val automatic = async { rig.session.changeQuality(null) }
      runCurrent()
      val restore = JSONObject(link.sent.last().second!!.toString(Charsets.UTF_8))
      assertEquals(8_000_000, restore.getInt("bitrate"))
      link.settings(settings(8_000_000, answering = restore.getInt("token")))
      automatic.await()
      assertNull(rig.session.qualityPinnedBitrate)
      rig.session.disconnect()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun autoUndoesTheChangeAndLeavesAChangedMacAlone() = runTest {
    Dispatchers.setMain(FixtureMain(StandardTestDispatcher(testScheduler)))
    try {
      val rig = Rig()
      val link = rig.connect()
      link.settings(settings(15_000_000))

      val pinning = async { rig.session.changeQuality(25_000_000) }
      runCurrent()
      val pinToken = JSONObject(link.sent.last().second!!.toString(Charsets.UTF_8)).getInt("token")
      link.settings(settings(25_000_000, answering = pinToken))
      pinning.await()
      assertEquals(25_000_000, rig.session.qualityPinnedBitrate)

      val automatic = async { rig.session.changeQuality(null) }
      runCurrent()
      val restore = JSONObject(link.sent.last().second!!.toString(Charsets.UTF_8))
      assertEquals(15_000_000, restore.getInt("bitrate"))
      link.settings(settings(15_000_000, answering = restore.getInt("token")))
      automatic.await()
      assertNull(rig.session.qualityPinnedBitrate)

      // Pin again, then the Mac's own user changes it: Auto clears the pin
      // and sends nothing rather than reverting a newer Mac choice.
      val secondPin = async { rig.session.changeQuality(40_000_000) }
      runCurrent()
      val secondToken = JSONObject(link.sent.last().second!!.toString(Charsets.UTF_8)).getInt("token")
      link.settings(settings(40_000_000, answering = secondToken))
      secondPin.await()
      link.settings(settings(80_000_000))
      val writes = link.attempts.size
      val noop = rig.session.changeQuality(null)
      assertTrue(noop.applied)
      assertEquals(writes, link.attempts.size)
      assertNull(rig.session.qualityPinnedBitrate)
      assertEquals(80_000_000, rig.session.hostSettings?.bitrate)
      rig.session.disconnect()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun disconnectRejectsAWaitingChangeAndClearsTheState() = runTest {
    Dispatchers.setMain(FixtureMain(StandardTestDispatcher(testScheduler)))
    try {
      val rig = Rig()
      val link = rig.connect()
      link.settings(settings(15_000_000))
      val changing = async { runCatching { rig.session.changeQuality(25_000_000) } }
      runCurrent()
      rig.session.disconnect()
      val failure = changing.await().exceptionOrNull()
      assertTrue(failure is MirrorModuleError)
      assertNull(rig.session.hostSettings)
      assertNull(rig.session.qualityPendingBitrate)
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun unansweredChangeTimesOut() = runTest {
    Dispatchers.setMain(FixtureMain(StandardTestDispatcher(testScheduler)))
    try {
      val rig = Rig()
      val link = rig.connect()
      link.settings(settings(15_000_000))
      val changing = async { runCatching { rig.session.changeQuality(25_000_000) } }
      runCurrent()
      advanceTimeBy(15_000_000_001)
      runCurrent()
      val failure = changing.await().exceptionOrNull()
      assertEquals("timeout", (failure as MirrorModuleError).code)
      assertNull(rig.session.qualityPendingBitrate)
      rig.session.disconnect()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun windowListAndOtherKindsDoNotClearOrReplaceTheQuality() = runTest {
    Dispatchers.setMain(FixtureMain(StandardTestDispatcher(testScheduler)))
    try {
      val rig = Rig()
      val link = rig.connect()
      link.list(offer(1))
      link.settings(settings(15_000_000))
      link.list(offer(2))
      link.message(MirrorWireKind.MAC_INFO, """{"name":"Fixture"}""")
      assertEquals(15_000_000, rig.session.hostSettings?.bitrate)
      assertEquals(MirrorSession.Share.None, rig.session.share)
      assertEquals(emptyList<MirrorWireKind>(), link.writes)
      rig.session.disconnect()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun malformedSettingsAreIgnoredWhole() {
    for (json in listOf(
      """{"settings":{"maxFPS":60,"bitrate":"15000000","captureScale":2}}""",
      """{"settings":{"maxFPS":60,"bitrate":15000000.5,"captureScale":2}}""",
      """{"settings":{"maxFPS":60,"captureScale":2}}""",
      """{"settings":{"maxFPS":60,"bitrate":15000000,"captureScale":0}}""",
      """{"settings":{"maxFPS":60,"bitrate":15000000,"captureScale":2},"answering":"7"}""",
      """not json""",
    )) {
      assertNull(json, parseMirrorHostSettings(json.toByteArray()))
    }
    val ok = parseMirrorHostSettings(
      """{"settings":{"maxFPS":60,"bitrate":15000000,"captureScale":2},"answering":7}""".toByteArray(),
    )
    assertEquals(15_000_000, ok?.bitrate)
    assertEquals(7, ok?.answering)
    // No choices on the wire: this build's copy of the Mac's menu choices.
    assertEquals(MIRROR_MAX_FPS_CHOICES, ok?.maxFPSChoices())
    assertEquals(MIRROR_CAPTURE_SCALE_CHOICES, ok?.captureScaleChoices())

    val withChoices = parseMirrorHostSettings(
      """{"settings":{"maxFPS":60,"bitrate":15000000,"captureScale":2},
         "choices":{"maxFPS":[30,60,120],"captureScale":[2,1.5,1]}}""".toByteArray(),
    )
    assertEquals(listOf(30, 60, 120), withChoices?.maxFPSChoices())
    assertEquals(listOf(2.0, 1.5, 1.0), withChoices?.captureScaleChoices())

    // Advisory choices never cost the settings: a malformed one is ignored.
    val badChoices = parseMirrorHostSettings(
      """{"settings":{"maxFPS":60,"bitrate":15000000,"captureScale":2},"choices":{"maxFPS":"all"}}""".toByteArray(),
    )
    assertEquals(15_000_000, badChoices?.bitrate)
    assertNull(badChoices?.choices)
  }

  @Test
  fun frameRateChangeSendsOnlyMaxFPSAndItsAnswerUpdatesTheShownState() = runTest {
    Dispatchers.setMain(FixtureMain(StandardTestDispatcher(testScheduler)))
    try {
      val rig = Rig()
      val link = rig.connect()
      link.settings(settings(15_000_000))

      val changing = async { rig.session.changeQualityField(MirrorQualityField.MAX_FPS, 120.0) }
      runCurrent()
      val payload = JSONObject(link.sent.last().second!!.toString(Charsets.UTF_8))
      assertEquals(setOf("token", "maxFPS"), payload.keys().asSequence().toSet())
      assertEquals(120, payload.getInt("maxFPS"))
      assertEquals(120, rig.session.qualityPendingMaxFPS)
      assertNull(rig.session.qualityPendingBitrate)
      assertNull(rig.session.qualityPendingCaptureScale)
      assertFalse(changing.isCompleted)
      // Only the frame rate: no share, display, resolution or bitrate request rides along.
      assertEquals(listOf(MirrorWireKind.CHANGE_SETTINGS), link.writes.toList())

      link.settings(settings(15_000_000, maxFPS = 120, answering = payload.getInt("token")))
      val answer = changing.await()
      assertTrue(answer.applied)
      assertEquals(MirrorQualityField.MAX_FPS, answer.field)
      assertEquals(120.0, answer.requested)
      // The answer is the shown state: the Mac's 120, pinned by this device.
      assertEquals(120, rig.session.hostSettings?.maxFPS)
      assertEquals(120, rig.session.qualityPinnedMaxFPS)
      assertNull(rig.session.qualityPendingMaxFPS)
      // The bitrate did not ride along.
      assertEquals(15_000_000, rig.session.hostSettings?.bitrate)
      rig.session.disconnect()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun resolutionChangeSendsOnlyCaptureScale() = runTest {
    Dispatchers.setMain(FixtureMain(StandardTestDispatcher(testScheduler)))
    try {
      val rig = Rig()
      val link = rig.connect()
      link.settings(settings(15_000_000))

      val changing = async {
        rig.session.changeQualityField(MirrorQualityField.CAPTURE_SCALE, 1.0)
      }
      runCurrent()
      val payload = JSONObject(link.sent.last().second!!.toString(Charsets.UTF_8))
      assertEquals(setOf("token", "captureScale"), payload.keys().asSequence().toSet())
      assertEquals(1.0, payload.getDouble("captureScale"), 0.0)
      assertEquals(1.0, rig.session.qualityPendingCaptureScale)
      assertEquals(listOf(MirrorWireKind.CHANGE_SETTINGS), link.writes.toList())

      link.settings(settings(15_000_000, captureScale = 1.0, answering = payload.getInt("token")))
      val answer = changing.await()
      assertTrue(answer.applied)
      assertEquals(1.0, rig.session.hostSettings?.captureScale)
      assertEquals(1.0, rig.session.qualityPinnedCaptureScale)
      assertEquals(60, rig.session.hostSettings?.maxFPS)
      rig.session.disconnect()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun autoWithoutAPinWritesNothing() = runTest {
    Dispatchers.setMain(FixtureMain(StandardTestDispatcher(testScheduler)))
    try {
      val rig = Rig()
      val link = rig.connect()
      link.settings(settings(15_000_000))

      val automatic = rig.session.changeQualityField(MirrorQualityField.MAX_FPS, null)
      assertTrue(automatic.applied)
      assertNull(automatic.requested)
      assertEquals(emptyList<MirrorWireKind>(), link.attempts)
      assertNull(rig.session.qualityPinnedMaxFPS)
      assertEquals(60, rig.session.hostSettings?.maxFPS)
      rig.session.disconnect()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun aRefusedFrameRateKeepsTheMacsValue() = runTest {
    Dispatchers.setMain(FixtureMain(StandardTestDispatcher(testScheduler)))
    try {
      val rig = Rig()
      val link = rig.connect()
      link.settings(settings(15_000_000))
      val changing = async { rig.session.changeQualityField(MirrorQualityField.MAX_FPS, 120.0) }
      runCurrent()
      // The Mac keeps 60 and answers in the field that was asked.
      link.settings(settings(15_000_000, maxFPS = 60, answering = token(link)))
      val answer = changing.await()
      assertFalse(answer.applied)
      assertEquals(60, answer.settings.maxFPS)
      assertEquals(60, rig.session.hostSettings?.maxFPS)
      assertNull(rig.session.qualityPinnedMaxFPS)
      rig.session.disconnect()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun aValueTheMacDoesNotOfferIsRefusedBeforeAnyWrite() = runTest {
    Dispatchers.setMain(FixtureMain(StandardTestDispatcher(testScheduler)))
    try {
      val rig = Rig()
      val link = rig.connect()
      // SettingsChoices.maxFPS is 60 and 120: 30 is not offered.
      link.settings(settings(15_000_000))
      val refused = runCatching { rig.session.changeQualityField(MirrorQualityField.MAX_FPS, 30.0) }
      assertEquals("notOffered", (refused.exceptionOrNull() as MirrorModuleError).code)
      assertEquals(emptyList<MirrorWireKind>(), link.attempts)

      // A Mac that advertises 30 widens what this client takes.
      link.settings(settings(15_000_000, choices = """{"maxFPS":[30,60,120]}"""))
      val changing = async { rig.session.changeQualityField(MirrorQualityField.MAX_FPS, 30.0) }
      runCurrent()
      val payload = JSONObject(link.sent.last().second!!.toString(Charsets.UTF_8))
      assertEquals(30, payload.getInt("maxFPS"))
      link.settings(settings(15_000_000, maxFPS = 30, answering = payload.getInt("token")))
      assertTrue(changing.await().applied)
      rig.session.disconnect()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun aHostUpdateThatMovesTheFrameRateRetiresThePin() = runTest {
    Dispatchers.setMain(FixtureMain(StandardTestDispatcher(testScheduler)))
    try {
      val rig = Rig()
      val link = rig.connect()
      link.settings(settings(15_000_000))
      val pinning = async { rig.session.changeQualityField(MirrorQualityField.MAX_FPS, 120.0) }
      runCurrent()
      link.settings(settings(15_000_000, maxFPS = 120, answering = token(link)))
      pinning.await()
      assertEquals(120, rig.session.qualityPinnedMaxFPS)

      // The Mac's user moves it: the pin no longer names what runs.
      link.settings(settings(15_000_000, maxFPS = 60))
      assertNull(rig.session.qualityPinnedMaxFPS)
      val writes = link.attempts.size
      val automatic = rig.session.changeQualityField(MirrorQualityField.MAX_FPS, null)
      assertTrue(automatic.applied)
      assertEquals(writes, link.attempts.size)
      rig.session.disconnect()
    } finally {
      Dispatchers.resetMain()
    }
  }

  private class Rig(val session: MirrorSession = MirrorSession(UnavailableFrameDecoder())) {
    private var link: FakeLink? = null

    init {
      session.transport = object : MirrorTransport {
        override suspend fun open(
          macId: String,
          owner: Int,
          onMessage: suspend (MirrorInbound) -> Unit,
          onClose: suspend (MirrorGoodbye) -> Unit,
        ): MirrorLink = FakeLink(owner, onMessage).also { link = it }
      }
    }

    suspend fun connect(): FakeLink {
      session.connect("fixture", "fixture")
      return requireNotNull(link)
    }
  }

  private class FakeLink(
    private val owner: Int,
    private val receive: suspend (MirrorInbound) -> Unit,
  ) : MirrorLink {
    val attempts = mutableListOf<MirrorWireKind>()
    val writes = mutableListOf<MirrorWireKind>()
    val sent = mutableListOf<Pair<MirrorWireKind, ByteArray?>>()
    /** Pauses a write after it is attempted and before its commit authorization. */
    var writeHold: CompletableDeferred<Unit>? = null

    override suspend fun send(kind: MirrorWireKind, payload: ByteArray?, authorize: suspend () -> Boolean) {
      attempts += kind
      writeHold?.await()
      if (!authorize()) return
      writes += kind
      sent += kind to payload
    }

    override suspend fun close() = Unit

    suspend fun list(json: String) = message(MirrorWireKind.WINDOW_LIST, json)

    suspend fun settings(json: String) = message(MirrorWireKind.HOST_SETTINGS, json)

    suspend fun message(kind: MirrorWireKind, json: String) =
      receive(MirrorInbound(owner, kind, json.toByteArray()))
  }

  /** Main.immediate runs inline on the fixture thread, while Main queues normal delivery. */
  private class FixtureMain(private val queued: CoroutineDispatcher) : MainCoroutineDispatcher() {
    private val mainThread = Thread.currentThread()

    override val immediate: MainCoroutineDispatcher = object : MainCoroutineDispatcher() {
      override val immediate get() = this
      override fun isDispatchNeeded(context: CoroutineContext) = Thread.currentThread() !== mainThread
      override fun dispatch(context: CoroutineContext, block: Runnable) =
        this@FixtureMain.dispatch(context, block)
    }

    override fun dispatch(context: CoroutineContext, block: Runnable) = queued.dispatch(context, block)
  }

  companion object {
    private fun token(link: FakeLink): Int =
      JSONObject(link.sent.last().second!!.toString(Charsets.UTF_8)).getInt("token")

    private fun settings(
      bitrate: Int,
      answering: Int? = null,
      captureScale: Double = 2.0,
      maxFPS: Int = 60,
      away: Boolean? = null,
      choices: String? = null,
    ): String {
      val awayJson = away?.let {
        ",\"away\":{\"homeBitrate\":15000000,\"awayBitrate\":4000000," +
          "\"thisConnectionAway\":$it,\"awayRunning\":false}"
      } ?: ""
      val choicesJson = choices?.let { ",\"choices\":$it" } ?: ""
      return """
        {"settings":{"maxFPS":$maxFPS,"bitrate":$bitrate,"captureScale":$captureScale,
          "prioritizeSpeed":false,"virtualDisplay":false},
         "persistent":true,"virtualDisplayAvailable":true,"softwareEncoder":false,
         "stream":{"width":1512,"height":982,"fps":$maxFPS,"mbps":${bitrate / 1_000_000},"onVirtualDisplay":false}
         $awayJson
         $choicesJson
         ${answering?.let { ",\"answering\":$it" } ?: ""}}
      """
    }

    private const val builtInDisplay = "22222222-2222-4222-8222-222222222222"

    private fun offer(revision: Int): String = """
      {"macName":"Fixture","windows":[],"viewerModes":{
        "active":"mirror",
        "mirror":{"displays":[{"id":"$builtInDisplay","name":"Built-in"}],
          "display":"$builtInDisplay","canControl":true,"pictureScope":"55555555-5555-8555-8555-555555555555"},
        "generation":"11111111-1111-4111-8111-11111111111$revision","offered":["mirror","windows"]}}
    """
  }
}
