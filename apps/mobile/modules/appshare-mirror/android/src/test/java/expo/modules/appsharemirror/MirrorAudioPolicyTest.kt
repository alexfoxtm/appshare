package expo.modules.appsharemirror

import expo.modules.appsharemirror.MirrorMicPolicy as Mic
import expo.modules.appsharemirror.MirrorSoundPolicy as Sound
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class MirrorAudioPolicyTest {
  private val display = "22222222-2222-4222-8222-222222222222"
  private val picture = "33333333-3333-4333-8333-333333333333"
  private val nextPicture = "55555555-5555-4555-8555-555555555555"
  private val soundGrant = "66666666-6666-4666-8666-666666666666"
  private val soundSubscription = "77777777-7777-4777-8777-777777777777"
  private val secondSubscription = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
  private val thirdSubscription = "12121212-1212-4212-8212-121212121212"
  private val micGrant = "88888888-8888-4888-8888-888888888888"
  private val nextGrant = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
  private val micArm = "99999999-9999-4999-8999-999999999999"
  private val nextArm = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
  private val thirdArm = "13131313-1313-4313-8313-131313131313"
  private val fourthArm = "14141414-1414-4414-8414-141414141414"
  private val fifthArm = "15151515-1515-4515-8515-151515151515"
  private val app = Mic.ReceivingApp(
    "Voice", "com.example.voice", "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb", 42,
  )

  private fun binding(pictureScope: String = picture, revision: Long = 7) = MirrorAudioBinding(
    owner = 1,
    focusId = "focus-1",
    launchID = "11111111-1111-4111-8111-111111111111",
    display = display,
    pictureScope = pictureScope,
    displayGeneration = 3,
    revision = revision,
  )

  @Test
  fun deliberateSoundAndIndependentMicSucceedOnlyOnTheExactCurrentSession() {
    assertNull(Sound.initial.offer)
    assertNull(Mic.initial.offer)
    val current = binding()

    var sound = Sound.reduce(
      Sound.initial,
      Sound.Event.Bind(current),
    ).state
    sound = Sound.reduce(sound, Sound.Event.Offer(current, soundGrant)).state
    val listen = Sound.reduce(
      sound,
      Sound.Event.Listen(current, soundGrant, soundSubscription),
    )
    assertEquals(
      listOf(
        Sound.Effect.AcquirePlaybackFocus,
        Sound.Effect.SendListen(soundGrant, soundSubscription, true),
      ),
      listen.effects,
    )
    val floor = Sound.reduce(
      listen.state,
      Sound.Event.Format(soundGrant, soundSubscription, 0),
    )
    assertEquals(
      listOf(Sound.Effect.StartPlayback(soundGrant, soundSubscription, 0)),
      floor.effects,
    )
    val play = Sound.reduce(
      listen.state,
      Sound.Event.Format(soundGrant, soundSubscription, 4),
    )
    assertEquals(
      listOf(Sound.Effect.StartPlayback(soundGrant, soundSubscription, 4)),
      play.effects,
    )
    assertTrue(play.state.admits(soundGrant, soundSubscription, 4))
    val ceiling = Sound.reduce(
      play.state,
      Sound.Event.Format(soundGrant, soundSubscription, 65535),
    )
    assertEquals(
      listOf(Sound.Effect.StartPlayback(soundGrant, soundSubscription, 65535)),
      ceiling.effects,
    )

    var mic = Mic.reduce(Mic.initial, Mic.Event.Bind(current)).state
    mic = Mic.reduce(mic, Mic.Event.Offer(current, micGrant, app)).state
    mic = Mic.reduce(
      mic,
      Mic.Event.PermissionChanged(Mic.Permission.NOT_DETERMINED),
    ).state
    val requested = Mic.reduce(
      mic,
      Mic.Event.Share(
        current, Mic.Offer(micGrant, app), micArm,
        Mic.Availability.AVAILABLE, Mic.Permission.NOT_DETERMINED,
      ),
    )
    val original = requireNotNull(requested.state.pending)
    assertEquals(listOf(Mic.Effect.RequestMicrophonePermission(original)), requested.effects)
    val arm = Mic.reduce(
      requested.state,
      Mic.Event.PermissionResult(
        original, Mic.Permission.GRANTED, Mic.Availability.AVAILABLE,
      ),
    )
    assertEquals(listOf(Mic.Effect.SendOffer(micGrant, micArm)), arm.effects)
    val idle = Mic.reduce(
      arm.state,
      Mic.Event.MacState(current, micGrant, micArm, inUse = false),
    )
    assertEquals(emptyList<Mic.Effect>(), idle.effects)
    val demand = Mic.reduce(
      idle.state,
      Mic.Event.MacState(current, micGrant, micArm, inUse = true),
    )
    assertEquals(listOf(Mic.Effect.OpenCapture(micGrant, micArm)), demand.effects)
    val micFloor = Mic.reduce(
      demand.state,
      Mic.Event.Captured(micGrant, micArm, 0),
    )
    assertEquals(listOf(Mic.Effect.SendFormat(micGrant, micArm, 0)), micFloor.effects)
    val format = Mic.reduce(
      demand.state,
      Mic.Event.Captured(micGrant, micArm, 9),
    )
    assertEquals(listOf(Mic.Effect.SendFormat(micGrant, micArm, 9)), format.effects)
    assertTrue(format.state.admitsPacket(micGrant, micArm, 9))
    val micCeiling = Mic.reduce(
      format.state,
      Mic.Event.Captured(micGrant, micArm, 65535),
    )
    assertEquals(listOf(Mic.Effect.SendFormat(micGrant, micArm, 65535)), micCeiling.effects)
  }

  @Test
  fun staleHandlesLossesAndDeniedPermissionProduceNoDelivery() {
    val current = binding()
    val replaced = binding(pictureScope = nextPicture, revision = 8)
    val replacedApp = app.copy(launchID = "dddddddd-dddd-4ddd-8ddd-ddddddddddd1", pid = 43)

    var sound = Sound.reduce(
      Sound.initial,
      Sound.Event.Bind(current),
    ).state
    sound = Sound.reduce(sound, Sound.Event.Offer(current, soundGrant)).state
    sound = Sound.reduce(sound, Sound.Event.Bind(replaced)).state
    sound = Sound.reduce(sound, Sound.Event.Offer(replaced, soundGrant)).state
    assertNull(sound.offer)
    assertEquals(
      emptyList<Sound.Effect>(),
      Sound.reduce(sound, Sound.Event.Listen(replaced, soundGrant, soundSubscription)).effects,
    )

    sound = Sound.reduce(sound, Sound.Event.Bind(current)).state
    sound = Sound.reduce(sound, Sound.Event.Offer(current, nextGrant)).state
    sound = Sound.reduce(
      sound,
      Sound.Event.Listen(current, nextGrant, soundSubscription),
    ).state
    sound = Sound.reduce(
      sound,
      Sound.Event.Format(nextGrant, soundSubscription, 4),
    ).state
    val withdrawn = Sound.reduce(sound, Sound.Event.Offer(current, null))
    assertEquals(
      listOf(
        Sound.Effect.StopPlayback(nextGrant, soundSubscription),
        Sound.Effect.SendListen(nextGrant, soundSubscription, false),
        Sound.Effect.ReleasePlaybackFocus,
      ),
      withdrawn.effects,
    )
    assertFalse(withdrawn.state.admits(nextGrant, soundSubscription, 4))
    assertEquals(
      emptyList<Sound.Effect>(),
      Sound.reduce(
        withdrawn.state,
        Sound.Event.Format(nextGrant, soundSubscription, 5),
      ).effects,
    )
    assertEquals(
      withdrawn.state,
      Sound.reduce(withdrawn.state, Sound.Event.Offer(current, nextGrant)).state,
    )
    assertEquals(
      emptyList<Sound.Effect>(),
      Sound.reduce(
        withdrawn.state,
        Sound.Event.Listen(current, nextGrant, secondSubscription),
      ).effects,
    )

    var fresh = Sound.reduce(
      Sound.initial,
      Sound.Event.Bind(current),
    ).state
    fresh = Sound.reduce(fresh, Sound.Event.Offer(current, soundGrant)).state
    fresh = Sound.reduce(fresh, Sound.Event.Offer(current, null)).state
    fresh = Sound.reduce(fresh, Sound.Event.Offer(current, nextGrant)).state
    fresh = Sound.reduce(
      fresh,
      Sound.Event.Listen(current, nextGrant, secondSubscription),
    ).state
    assertEquals(
      fresh,
      Sound.reduce(fresh, Sound.Event.Offer(current, soundGrant)).state,
    )
    assertEquals(
      fresh,
      Sound.reduce(fresh, Sound.Event.Offer(replaced, null)).state,
    )
    assertEquals(
      emptyList<Sound.Effect>(),
      Sound.reduce(
        fresh,
        Sound.Event.Format(nextGrant, secondSubscription, -1),
      ).effects,
    )
    assertEquals(
      emptyList<Sound.Effect>(),
      Sound.reduce(
        fresh,
        Sound.Event.Format(nextGrant, secondSubscription, 65536),
      ).effects,
    )
    val atCeiling = Sound.reduce(
      fresh,
      Sound.Event.Format(nextGrant, secondSubscription, 65535),
    ).state
    assertEquals(
      emptyList<Sound.Effect>(),
      Sound.reduce(atCeiling, Sound.Event.Format(nextGrant, secondSubscription, 0)).effects,
    )

    val stoppedSound = Sound.reduce(
      atCeiling,
      Sound.Event.Stop(current, secondSubscription),
    )
    assertEquals(
      listOf(
        Sound.Effect.StopPlayback(nextGrant, secondSubscription),
        Sound.Effect.SendListen(nextGrant, secondSubscription, false),
        Sound.Effect.ReleasePlaybackFocus,
      ),
      stoppedSound.effects,
    )
    assertEquals(nextGrant, stoppedSound.state.offer)
    assertNull(stoppedSound.state.listening)
    val reListen = Sound.reduce(
      stoppedSound.state,
      Sound.Event.Listen(current, nextGrant, thirdSubscription),
    )
    assertEquals(
      listOf(
        Sound.Effect.AcquirePlaybackFocus,
        Sound.Effect.SendListen(nextGrant, thirdSubscription, true),
      ),
      reListen.effects,
    )
    assertEquals(
      emptyList<Sound.Effect>(),
      Sound.reduce(reListen.state, Sound.Event.Stop(current, secondSubscription)).effects,
    )

    val soundEnded = Sound.reduce(reListen.state, Sound.Event.Bind(replaced))
    assertEquals(
      listOf(
        Sound.Effect.SendListen(nextGrant, thirdSubscription, false),
        Sound.Effect.ReleasePlaybackFocus,
      ),
      soundEnded.effects,
    )
    assertNull(
      Sound.reduce(soundEnded.state, Sound.Event.Offer(replaced, nextGrant)).state.offer,
    )

    var bounded = Sound.reduce(
      Sound.initial,
      Sound.Event.Bind(current),
    ).state
    repeat(1024) { index ->
      val grant = "00000000-0000-4000-8000-" + index.toString(16).padStart(12, '0')
      bounded = Sound.reduce(bounded, Sound.Event.Offer(current, grant)).state
      bounded = Sound.reduce(bounded, Sound.Event.Offer(current, null)).state
    }
    assertEquals(1024, bounded.retiredGrants.size)
    assertNull(Sound.reduce(bounded, Sound.Event.Offer(current, soundGrant)).state.offer)
    assertEquals(
      bounded,
      Sound.reduce(
        bounded,
        Sound.Event.Offer(current, "00000000-0000-4000-8000-000000000000"),
      ).state,
    )

    var mic = Mic.reduce(Mic.initial, Mic.Event.Bind(current)).state
    mic = Mic.reduce(mic, Mic.Event.Offer(current, micGrant, app)).state
    val unknownShare = Mic.reduce(
      mic,
      Mic.Event.Share(
        current, Mic.Offer(micGrant, app), micArm,
        Mic.Availability.AVAILABLE, Mic.Permission.UNKNOWN,
      ),
    )
    assertEquals(emptyList<Mic.Effect>(), unknownShare.effects)
    assertNull(unknownShare.state.pending)
    assertNull(unknownShare.state.arm)
    val cachedGrant = Mic.reduce(
      mic,
      Mic.Event.PermissionChanged(Mic.Permission.GRANTED),
    ).state
    val unknownAfterGrant = Mic.reduce(
      cachedGrant,
      Mic.Event.Share(
        current, Mic.Offer(micGrant, app), micArm,
        Mic.Availability.AVAILABLE, Mic.Permission.UNKNOWN,
      ),
    )
    assertEquals(emptyList<Mic.Effect>(), unknownAfterGrant.effects)
    assertEquals(Mic.Permission.UNKNOWN, unknownAfterGrant.state.permission)
    mic = Mic.reduce(
      mic,
      Mic.Event.PermissionChanged(Mic.Permission.NOT_DETERMINED),
    ).state

    val firstPress = Mic.reduce(
      mic,
      Mic.Event.Share(
        current, Mic.Offer(micGrant, app), micArm,
        Mic.Availability.AVAILABLE, Mic.Permission.NOT_DETERMINED,
      ),
    )
    val firstQuestion = requireNotNull(firstPress.state.pending)
    assertEquals(
      listOf(Mic.Effect.RequestMicrophonePermission(firstQuestion)),
      firstPress.effects,
    )
    val late = Mic.Event.PermissionResult(
      firstQuestion, Mic.Permission.GRANTED, Mic.Availability.AVAILABLE,
    )
    val busy = Mic.reduce(firstPress.state, late.copy(availability = Mic.Availability.BUSY))
    assertTrue(busy.effects.isEmpty())
    assertNull(busy.state.pending)
    assertNull(busy.state.arm)
    assertEquals(busy.state, Mic.reduce(busy.state, late).state)
    val unavailable = Mic.Event.Share(
      current, Mic.Offer(micGrant, app), micArm,
      Mic.Availability.MISSING_CODEC, Mic.Permission.NOT_DETERMINED,
    )
    assertEquals(mic, Mic.reduce(mic, unavailable).state)
    val stopped = Mic.reduce(firstPress.state, Mic.Event.Stop(current, micArm)).state
    assertNull(stopped.pending)
    assertEquals(stopped, Mic.reduce(stopped, late).state)
    assertEquals(firstPress.state, Mic.reduce(firstPress.state, Mic.Event.Stop(replaced, micArm)).state)
    val superseded = Mic.reduce(
      firstPress.state,
      Mic.Event.PermissionChanged(Mic.Permission.GRANTED),
    ).state
    assertNull(superseded.pending)
    assertEquals(superseded, Mic.reduce(superseded, late).state)

    var retry = Mic.reduce(stopped, Mic.Event.Offer(current, micGrant, app)).state
    assertEquals(Mic.Offer(micGrant, app), retry.offer)
    val reusedArm = Mic.reduce(
      retry,
      Mic.Event.Share(
        current, Mic.Offer(micGrant, app), micArm,
        Mic.Availability.AVAILABLE, Mic.Permission.NOT_DETERMINED,
      ),
    )
    assertEquals(emptyList<Mic.Effect>(), reusedArm.effects)
    assertEquals(retry, reusedArm.state)
    val retryPress = Mic.reduce(
      retry,
      Mic.Event.Share(
        current, Mic.Offer(micGrant, app), nextArm,
        Mic.Availability.AVAILABLE, Mic.Permission.NOT_DETERMINED,
      ),
    )
    assertEquals(nextArm, retryPress.state.pending?.arm)
    assertEquals(
      listOf(Mic.Effect.RequestMicrophonePermission(requireNotNull(retryPress.state.pending))),
      retryPress.effects,
    )

    val backgrounded = Mic.reduce(retryPress.state, Mic.Event.Bind(null)).state
    assertEquals(Mic.Permission.UNKNOWN, backgrounded.permission)
    assertNull(backgrounded.offer)
    val rebound = Mic.reduce(backgrounded, Mic.Event.Bind(current)).state
    val reoffered = Mic.reduce(rebound, Mic.Event.Offer(current, micGrant, app))
    assertEquals(Mic.Offer(micGrant, app), reoffered.state.offer)
    assertEquals(emptyList<Mic.Effect>(), reoffered.effects)
    val thirdPress = Mic.reduce(
      reoffered.state,
      Mic.Event.Share(
        current, Mic.Offer(micGrant, app), thirdArm,
        Mic.Availability.AVAILABLE, Mic.Permission.NOT_DETERMINED,
      ),
    )
    assertEquals(thirdArm, thirdPress.state.pending?.arm)

    val replacement = Mic.reduce(
      thirdPress.state,
      Mic.Event.Offer(current, nextGrant, replacedApp),
    )
    assertNull(replacement.state.pending)
    assertEquals(Mic.Offer(nextGrant, replacedApp), replacement.state.offer)
    assertEquals(replacement.state, Mic.reduce(replacement.state, late).state)
    val secondPress = Mic.reduce(
      replacement.state,
      Mic.Event.Share(
        current, Mic.Offer(nextGrant, replacedApp), fifthArm,
        Mic.Availability.AVAILABLE, Mic.Permission.NOT_DETERMINED,
      ),
    )
    assertEquals(fifthArm, secondPress.state.pending?.arm)
    assertEquals(secondPress.state, Mic.reduce(secondPress.state, late).state)

    val micWithdrawn = Mic.reduce(thirdPress.state, Mic.Event.Offer(current, null, null))
    assertNull(micWithdrawn.state.offer)
    assertNull(micWithdrawn.state.pending)
    assertEquals(
      micWithdrawn.state,
      Mic.reduce(
        micWithdrawn.state,
        Mic.Event.Share(
          current, Mic.Offer(micGrant, app), fourthArm,
          Mic.Availability.AVAILABLE, Mic.Permission.GRANTED,
        ),
      ).state,
    )

    val staleOffer = Mic.Event.Offer(current, micGrant, app)
    assertNull(Mic.reduce(micWithdrawn.state, staleOffer).state.offer)
    assertEquals(secondPress.state, Mic.reduce(secondPress.state, staleOffer).state)
    val switched = Mic.reduce(thirdPress.state, Mic.Event.Bind(replaced)).state
    assertNull(Mic.reduce(switched, staleOffer.copy(binding = replaced)).state.offer)
    val grantedChain = Mic.reduce(thirdPress.state, Mic.Event.Stop(current, thirdArm)).state
    assertEquals(Mic.Offer(micGrant, app), grantedChain.offer)
    val grantedPress = Mic.reduce(
      grantedChain,
      Mic.Event.Share(
        current, Mic.Offer(micGrant, app), fourthArm,
        Mic.Availability.AVAILABLE, Mic.Permission.GRANTED,
      ),
    )
    assertEquals(listOf(Mic.Effect.SendOffer(micGrant, fourthArm)), grantedPress.effects)
    assertEquals(
      grantedPress.state,
      Mic.reduce(
        grantedPress.state,
        Mic.Event.MacState(replaced, micGrant, fourthArm, true),
      ).state,
    )
    assertEquals(
      grantedPress.state,
      Mic.reduce(
        grantedPress.state,
        Mic.Event.MacState(current, micGrant, nextArm, true),
      ).state,
    )
    assertEquals(
      grantedPress.state,
      Mic.reduce(
        grantedPress.state,
        Mic.Event.MacState(current, micGrant, fourthArm, inUse = false),
      ).state,
    )
    val demand = Mic.reduce(
      grantedPress.state,
      Mic.Event.MacState(current, micGrant, fourthArm, inUse = true),
    )
    assertEquals(listOf(Mic.Effect.OpenCapture(micGrant, fourthArm)), demand.effects)
    val micCaptured = Mic.reduce(
      demand.state,
      Mic.Event.Captured(micGrant, fourthArm, 9),
    ).state
    assertEquals(
      emptyList<Mic.Effect>(),
      Mic.reduce(micCaptured, Mic.Event.Captured(micGrant, fourthArm, 9)).effects,
    )
    assertEquals(
      micCaptured,
      Mic.reduce(
        micCaptured,
        Mic.Event.MacState(replaced, null, null, false),
      ).state,
    )
    val nilRetired = Mic.reduce(
      micCaptured,
      Mic.Event.MacState(current, null, null, false),
    )
    assertEquals(
      listOf(
        Mic.Effect.CloseCapture(micGrant, fourthArm),
        Mic.Effect.SendEnd(micGrant, fourthArm),
        Mic.Effect.ReleaseMicrophone,
      ),
      nilRetired.effects,
    )
    assertFalse(nilRetired.state.admitsPacket(micGrant, fourthArm, 9))
    assertEquals(
      emptyList<Mic.Effect>(),
      Mic.reduce(
        nilRetired.state,
        Mic.Event.MacState(current, micGrant, fourthArm, inUse = true),
      ).effects,
    )
    val lost = Mic.reduce(micCaptured, Mic.Event.End(Mic.Reason.INTERRUPTION))
    assertEquals(
      listOf(
        Mic.Effect.CloseCapture(micGrant, fourthArm),
        Mic.Effect.SendEnd(micGrant, fourthArm),
        Mic.Effect.ReleaseMicrophone,
      ),
      lost.effects,
    )
    assertEquals(Mic.Permission.UNKNOWN, lost.state.permission)
    assertNull(lost.state.binding)
    assertEquals(
      Mic.Permission.UNKNOWN,
      Mic.reduce(
        grantedPress.state,
        Mic.Event.End(Mic.Reason.PERMISSION),
      ).state.permission,
    )
    val reboundEnd = Mic.reduce(lost.state, Mic.Event.Bind(current)).state
    assertNull(Mic.reduce(reboundEnd, Mic.Event.Offer(current, micGrant, app)).state.offer)
    val replacedBinding = Mic.reduce(grantedPress.state, Mic.Event.Bind(replaced)).state
    assertEquals(Mic.Permission.UNKNOWN, replacedBinding.permission)
    assertNull(replacedBinding.offer)

    var denied = Mic.reduce(
      mic,
      Mic.Event.PermissionChanged(Mic.Permission.DENIED),
    ).state
    assertEquals(
      emptyList<Mic.Effect>(),
      Mic.reduce(
        denied,
        Mic.Event.Share(
          current, Mic.Offer(micGrant, app), micArm,
          Mic.Availability.AVAILABLE, Mic.Permission.DENIED,
        ),
      ).effects,
    )
    denied = Mic.reduce(
      denied,
      Mic.Event.PermissionChanged(Mic.Permission.GRANTED),
    ).state
    val direct = Mic.reduce(
      denied,
      Mic.Event.Share(
        current, Mic.Offer(micGrant, app), micArm,
        Mic.Availability.AVAILABLE, Mic.Permission.GRANTED,
      ),
    )
    assertEquals(listOf(Mic.Effect.SendOffer(micGrant, micArm)), direct.effects)
    assertEquals(
      emptyList<Mic.Effect>(),
      Mic.reduce(
        direct.state,
        Mic.Event.MacState(current, micGrant, nextArm, inUse = true),
      ).effects,
    )
  }
}
