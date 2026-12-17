package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Synthetic vectors for the Android focus decoder and reducer, mirroring the
 * offline iOS probe. No view, session, socket or user data: host messages go
 * through [MirrorFocusMessageDecoder] into [MirrorFocusPolicy], and only the
 * resulting IME show/hide intents are observed.
 */
class MirrorFocusKeyboardTest {
  private class Harness(engaged: Boolean = true) {
    val scope = MirrorFocusScope("session-1", "lease-1")
    var permitted = true
    val intents = mutableListOf<MirrorFocusDecision>()
    val keyboard = MirrorFocusKeyboard(permits = { permitted }, perform = { intents += it })

    init {
      if (engaged) keyboard.engage()
      keyboard.mount(scope)
      intents.clear()
    }

    fun send(
      sequence: Long,
      generation: Long,
      state: String = "editable",
      scope: String = "session-1",
    ): MirrorFocusDecision = keyboard.receive(
      mapOf("scope" to scope, "seq" to sequence, "generation" to generation, "state" to state),
    )
  }

  /**
   * The queued-call identity: a subscription names one connection epoch and
   * one mounted scope. The harness reuses real bridges, so engaging is
   * accepted exactly as in production while publishing no IME intent by
   * itself (there is no transport in this layer at all).
   */
  private class GateHarness {
    var epoch = 0
    val intents = mutableListOf<MirrorFocusDecision>()
    val gate = MirrorHostFocusGate { epoch }

    fun mount(scope: MirrorFocusScope): Pair<MirrorHostFocusSubscription, MirrorFocusKeyboard> {
      val keyboard = MirrorFocusKeyboard(permits = { true }, perform = { intents += it })
      keyboard.mount(scope)
      return requireNotNull(gate.mount(keyboard)) to keyboard
    }

    fun report(
      sequence: Long,
      generation: Long,
      state: String = "editable",
    ): Map<String, Any?> = mapOf(
      "scope" to "session-1", "seq" to sequence, "generation" to generation, "state" to state,
    )
  }

  /**
   * A reconnect advances the epoch and mounts a replacement, here under the
   * very same scope string. Only the epoch tells the two apart, so a queued
   * engage minted for the old connection must be refused, never redirected.
   */
  @Test
  fun queuedEngageFromPriorConnectionIsRefused() {
    val harness = GateHarness()
    val scope = MirrorFocusScope("session-1", "lease-1")
    val (first, firstBridge) = harness.mount(scope)
    assertTrue(harness.gate.engage(first))
    assertTrue(firstBridge.isEngaged)
    assertTrue("engaging publishes no IME intent", harness.intents.isEmpty())

    harness.epoch = 1
    assertFalse("a reconnect alone refuses the queued engage", harness.gate.engage(first))
    val (second, secondBridge) = harness.mount(scope)
    assertFalse("a queued engage from the old epoch is refused", harness.gate.engage(first))
    assertFalse(secondBridge.isEngaged)
    assertTrue("the current subscription still engages", harness.gate.engage(second))
    assertTrue(secondBridge.isEngaged)
    assertTrue(harness.intents.isEmpty())
  }

  /** A subscription that does not name the mounted session and lease engages nothing. */
  @Test
  fun engageWithWrongScopeIsRefused() {
    val harness = GateHarness()
    val (current, bridge) = harness.mount(MirrorFocusScope("session-1", "lease-1"))
    assertFalse(harness.gate.engage(current.copy(scope = MirrorFocusScope("session-1", "lease-2"))))
    assertFalse(harness.gate.engage(current.copy(scope = MirrorFocusScope("session-2", "lease-1"))))
    assertFalse(bridge.isEngaged)
    assertTrue(harness.gate.engage(current))
    assertTrue(bridge.isEngaged)
  }

  /**
   * The wire scope names only the session, and a reconnect may reuse it. A
   * report queued from the prior connection carries that same session string,
   * so without the subscription epoch it would land on the replacement.
   */
  @Test
  fun lateReportFromPriorConnectionIsDropped() {
    val harness = GateHarness()
    val (first, firstBridge) = harness.mount(MirrorFocusScope("session-1", "lease-1"))
    assertTrue(harness.gate.engage(first))
    assertEquals(MirrorFocusDecision.SHOW_KEYBOARD, harness.gate.receive(first, harness.report(1, 7)))
    assertTrue(firstBridge.keyboardVisible)

    harness.epoch = 1
    val (second, secondBridge) = harness.mount(MirrorFocusScope("session-1", "lease-2"))
    assertTrue(harness.gate.engage(second))
    assertEquals(MirrorFocusDecision.NONE, harness.gate.receive(first, harness.report(2, 7)))
    assertFalse(secondBridge.keyboardVisible)
    assertEquals(
      "the replacement's own report still applies",
      MirrorFocusDecision.SHOW_KEYBOARD,
      harness.gate.receive(second, harness.report(2, 7)),
    )
    assertTrue(secondBridge.keyboardVisible)
  }

  /** Retirement is final: the old subscription can neither engage nor deliver again. */
  @Test
  fun retiredSubscriptionCanNeverReturn() {
    val harness = GateHarness()
    val (subscription, bridge) = harness.mount(MirrorFocusScope("session-1", "lease-1"))
    assertTrue(harness.gate.engage(subscription))
    harness.gate.retire()
    assertFalse(harness.gate.engage(subscription))
    assertEquals(MirrorFocusDecision.NONE, harness.gate.receive(subscription, harness.report(1, 1)))
    assertFalse(bridge.keyboardVisible)
  }

  /** The first editable report opens the IME; a re-publication of the same editor never re-opens it. */
  @Test
  fun editableShowsOnce() {
    val harness = Harness()
    assertEquals(MirrorFocusDecision.SHOW_KEYBOARD, harness.send(1, 7))
    assertTrue(harness.keyboard.keyboardVisible)
    assertEquals("same editor, bigger sequence is a repeat", MirrorFocusDecision.NONE, harness.send(2, 7))
    assertEquals("an equal sequence changes nothing", MirrorFocusDecision.NONE, harness.send(2, 9))
    assertEquals(MirrorFocusDecision.NONE, harness.send(3, 7))
    assertEquals(listOf(MirrorFocusDecision.SHOW_KEYBOARD), harness.intents)
  }

  /** Hide is bound to the editor that was focused: a bigger sequence for it stays hidden. */
  @Test
  fun repeatAfterHideStaysHidden() {
    val harness = Harness()
    assertEquals(MirrorFocusDecision.SHOW_KEYBOARD, harness.send(1, 7))
    harness.keyboard.recordManualHide()
    assertFalse(harness.keyboard.keyboardVisible)
    assertTrue(harness.keyboard.suppressed)
    assertEquals("a re-published editor never clears Hide", MirrorFocusDecision.NONE, harness.send(2, 7))
    assertEquals(MirrorFocusDecision.NONE, harness.send(3, 7))
    assertFalse(harness.keyboard.keyboardVisible)
  }

  /** A new editor epoch is a new focus and clears Hide. */
  @Test
  fun differentFieldClearsHide() {
    val harness = Harness()
    assertEquals(MirrorFocusDecision.SHOW_KEYBOARD, harness.send(1, 7))
    harness.keyboard.recordManualHide()
    assertEquals(MirrorFocusDecision.NONE, harness.send(2, 7))
    assertEquals("a genuinely different field clears Hide", MirrorFocusDecision.SHOW_KEYBOARD, harness.send(3, 8))
    assertFalse(harness.keyboard.suppressed)
    assertTrue(harness.keyboard.keyboardVisible)
  }

  /**
   * Generation zero is no identity, not editor zero: it must not rebind Hide
   * to the previous editor, and a later identity is not a confirmed change.
   */
  @Test
  fun noGenerationKeepsHide() {
    val harness = Harness()
    assertEquals(MirrorFocusDecision.SHOW_KEYBOARD, harness.send(1, 5))
    harness.keyboard.recordManualHide()
    assertEquals(MirrorFocusDecision.NONE, harness.send(2, 0))
    assertTrue(harness.keyboard.suppressed)
    assertEquals("an identity after a nil report is not a change", MirrorFocusDecision.NONE, harness.send(3, 6))
    harness.keyboard.recordExplicitShow()
    assertFalse(harness.keyboard.suppressed)
  }

  /** Unknown never opens, never closes and never clears Hide. */
  @Test
  fun unknownNeverActs() {
    val harness = Harness()
    assertEquals(MirrorFocusDecision.SHOW_KEYBOARD, harness.send(1, 5))
    assertEquals("unknown never closes", MirrorFocusDecision.NONE, harness.send(2, 5, "unknown"))
    assertTrue(harness.keyboard.keyboardVisible)
    harness.keyboard.recordManualHide()
    assertEquals(MirrorFocusDecision.NONE, harness.send(3, 5, "unknown"))
    assertTrue("unknown never clears Hide", harness.keyboard.suppressed)
    assertEquals("unknown never opens", MirrorFocusDecision.NONE, harness.send(4, 6, "unknown"))
    assertFalse(harness.keyboard.keyboardVisible)
  }

  /** Unknown still advances the ordering watermark, so an older report cannot replay. */
  @Test
  fun unknownPreservesWatermark() {
    val harness = Harness()
    assertEquals(MirrorFocusDecision.SHOW_KEYBOARD, harness.send(1, 1))
    harness.keyboard.recordManualHide()
    assertEquals(MirrorFocusDecision.NONE, harness.send(3, 1, "unknown"))
    assertEquals("a stale report after unknown is dropped", MirrorFocusDecision.NONE, harness.send(2, 1))
    assertTrue(harness.keyboard.suppressed)
    assertEquals("same epoch republished keeps Hide", MirrorFocusDecision.NONE, harness.send(4, 1))
    assertTrue(harness.keyboard.suppressed)
  }

  @Test
  fun staleAndForeignDropped() {
    val harness = Harness()
    assertEquals(MirrorFocusDecision.SHOW_KEYBOARD, harness.send(5, 1))
    assertEquals("an older sequence is stale", MirrorFocusDecision.NONE, harness.send(4, 2))
    assertEquals("another session is foreign", MirrorFocusDecision.NONE, harness.send(5, 2, scope = "session-2"))
    assertTrue(harness.keyboard.keyboardVisible)
    assertEquals(listOf(MirrorFocusDecision.SHOW_KEYBOARD), harness.intents)
  }

  @Test
  fun manualHideSuppresses() {
    val harness = Harness()
    assertEquals(MirrorFocusDecision.SHOW_KEYBOARD, harness.send(1, 1))
    harness.keyboard.recordManualHide()
    assertFalse(harness.keyboard.keyboardVisible)
    assertTrue(harness.keyboard.suppressed)
    assertEquals("manual Hide survives the same-field repeat", MirrorFocusDecision.NONE, harness.send(2, 1))
    harness.keyboard.recordExplicitShow()
    assertFalse("explicit Show clears Hide", harness.keyboard.suppressed)
  }

  @Test
  fun notEditableDismisses() {
    val harness = Harness()
    assertEquals(MirrorFocusDecision.SHOW_KEYBOARD, harness.send(1, 1))
    assertEquals(MirrorFocusDecision.HIDE_KEYBOARD, harness.send(2, 1, "notEditable"))
    assertFalse(harness.keyboard.keyboardVisible)
    assertEquals("the next epoch is a re-entry", MirrorFocusDecision.SHOW_KEYBOARD, harness.send(3, 2))
  }

  @Test
  fun blurAndUnmountDismiss() {
    val harness = Harness()
    assertEquals(MirrorFocusDecision.SHOW_KEYBOARD, harness.send(1, 1))
    harness.keyboard.recordBlur()
    assertFalse(harness.keyboard.keyboardVisible)
    assertFalse(harness.keyboard.suppressed)
    assertEquals("re-entry after blur", MirrorFocusDecision.SHOW_KEYBOARD, harness.send(2, 1))
    harness.keyboard.unmount()
    assertFalse(harness.keyboard.keyboardVisible)
    assertEquals("events after unmount are isolated", MirrorFocusDecision.NONE, harness.send(3, 1))
  }

  /** A denied report advances only the replay watermark: it cannot open, and its sequence cannot be replayed later. */
  @Test
  fun permissionGatesShow() {
    val harness = Harness()
    harness.permitted = false
    assertEquals(MirrorFocusDecision.NONE, harness.send(1, 1))
    assertFalse(harness.keyboard.keyboardVisible)
    harness.permitted = true
    assertEquals("the denied sequence is watermarked", MirrorFocusDecision.NONE, harness.send(1, 1))
    assertEquals(MirrorFocusDecision.SHOW_KEYBOARD, harness.send(2, 1))
  }

  /** Host focus metadata is a negotiated capability: without it nothing a host sends can change the keyboard. */
  @Test
  fun disengagedIsInert() {
    val harness = Harness(engaged = false)
    assertEquals(MirrorFocusDecision.NONE, harness.send(1, 1))
    assertFalse(harness.keyboard.keyboardVisible)
    harness.keyboard.recordManualHide()
    assertFalse(harness.keyboard.suppressed)
    harness.keyboard.recordExplicitShow()
    assertFalse(harness.keyboard.suppressed)
    harness.keyboard.engage()
    assertEquals(MirrorFocusDecision.SHOW_KEYBOARD, harness.send(1, 1))
  }

  /** A mount is a fresh lifetime: a keyboard shown for the old scope is hidden first. */
  @Test
  fun mountHidesPreviousLifetime() {
    val harness = Harness()
    assertEquals(MirrorFocusDecision.SHOW_KEYBOARD, harness.send(1, 1))
    harness.keyboard.mount(MirrorFocusScope("session-1", "lease-2"))
    assertFalse(harness.keyboard.keyboardVisible)
    assertEquals(listOf(MirrorFocusDecision.SHOW_KEYBOARD, MirrorFocusDecision.HIDE_KEYBOARD), harness.intents)
    assertEquals(MirrorFocusDecision.NONE, harness.send(2, 1, scope = "session-2"))
    assertFalse("a foreign scope never reaches the new lifetime", harness.keyboard.keyboardVisible)
  }

  @Test
  fun malformedMessages() {
    val harness = Harness()
    assertEquals(MirrorFocusDecision.NONE, harness.keyboard.receive(emptyMap()))
    assertEquals(
      "missing state",
      MirrorFocusDecision.NONE,
      harness.keyboard.receive(mapOf("scope" to "session-1", "seq" to 1, "generation" to 1)),
    )
    assertEquals(
      "a boolean is not a sequence",
      MirrorFocusDecision.NONE,
      harness.keyboard.receive(
        mapOf("scope" to "session-1", "seq" to true, "generation" to 1, "state" to "editable"),
      ),
    )
    assertEquals(
      "a negative sequence",
      MirrorFocusDecision.NONE,
      harness.keyboard.receive(
        mapOf("scope" to "session-1", "seq" to -1, "generation" to 1, "state" to "editable"),
      ),
    )
    assertEquals(
      "a fractional sequence",
      MirrorFocusDecision.NONE,
      harness.keyboard.receive(
        mapOf("scope" to "session-1", "seq" to 1.5, "generation" to 1, "state" to "editable"),
      ),
    )
    assertEquals(
      "an empty scope",
      MirrorFocusDecision.NONE,
      harness.keyboard.receive(
        mapOf("scope" to "", "seq" to 1, "generation" to 1, "state" to "editable"),
      ),
    )
    assertEquals(
      "an unknown state",
      MirrorFocusDecision.NONE,
      harness.keyboard.receive(
        mapOf("scope" to "session-1", "seq" to 1, "generation" to 1, "state" to "maybe"),
      ),
    )
    // Extra fields are forward compatible; the four used fields still decide.
    assertEquals(
      MirrorFocusDecision.SHOW_KEYBOARD,
      harness.keyboard.receive(
        mapOf(
          "scope" to "session-1", "seq" to 1, "generation" to 1, "state" to "editable",
          "host" to "studio",
        ),
      ),
    )
    assertEquals(
      MirrorFocusMessage("session-1", 2uL, 3uL, MirrorFocusKind.NOT_EDITABLE),
      MirrorFocusMessageDecoder.decode(
        """{"scope":"session-1","seq":2,"generation":3,"state":"notEditable"}""",
      ),
    )
    assertNull(MirrorFocusMessageDecoder.decode("""{"scope":"session-1","seq":2,"state":"editable"}"""))
    assertNull(MirrorFocusMessageDecoder.decode("not json"))
  }

  /**
   * A kind-207 text hint is the one entry point that engages the bridge
   * itself: the Mac sends it only for a granted scope, and the session has
   * already matched the scope and tap. It opens the IME once; a `none` hint
   * closes it.
   */
  @Test
  fun fieldHintEngagesAndDrivesTheIme() {
    val intents = mutableListOf<MirrorFocusDecision>()
    val keyboard = MirrorFocusKeyboard(permits = { true }, perform = { intents += it })
    keyboard.mount(MirrorFocusScope("session-1", "lease-1"))
    assertFalse(keyboard.isEngaged)
    keyboard.receiveFieldHint(MirrorFieldFocus("0f5c2f5e-6a1b-4c3d-9e8f-0a1b2c3d4e5f", 1, "text", null))
    assertTrue(keyboard.isEngaged)
    assertTrue(keyboard.keyboardVisible)
    assertEquals(listOf(MirrorFocusDecision.SHOW_KEYBOARD), intents)
    keyboard.receiveFieldHint(MirrorFieldFocus("0f5c2f5e-6a1b-4c3d-9e8f-0a1b2c3d4e5f", 2, "none", null))
    assertFalse(keyboard.keyboardVisible)
    assertEquals(
      listOf(MirrorFocusDecision.SHOW_KEYBOARD, MirrorFocusDecision.HIDE_KEYBOARD),
      intents,
    )
  }

  /** No grant, no IME: a hint under a denied permission is watermarked and never opens. */
  @Test
  fun fieldHintWithoutGrantNeverOpens() {
    val intents = mutableListOf<MirrorFocusDecision>()
    val keyboard = MirrorFocusKeyboard(permits = { false }, perform = { intents += it })
    keyboard.mount(MirrorFocusScope("session-1", "lease-1"))
    keyboard.receiveFieldHint(MirrorFieldFocus("0f5c2f5e-6a1b-4c3d-9e8f-0a1b2c3d4e5f", 1, "text", null))
    assertFalse(keyboard.keyboardVisible)
    assertTrue(intents.isEmpty())
  }

  /**
   * The host message carries no field text, geometry or content, and neither
   * does the subscription or the transport gate: the bridge can only ever see
   * an opaque scope, an ordering number, an opaque editor token and a kind.
   */
  @Test
  fun wireShape() {
    val labels = MirrorFocusMessage::class.java.declaredFields.map { it.name }.toSet()
    assertEquals(setOf("scope", "sequence", "generation", "state"), labels)
    val forbidden = listOf("content", "text", "geometry", "field")
    assertFalse(labels.any { label -> forbidden.any { label.lowercase().contains(it) } })
    assertEquals(
      setOf("epoch", "scope"),
      MirrorHostFocusSubscription::class.java.declaredFields.map { it.name }.toSet(),
    )
    assertEquals(
      setOf("session", "lease"),
      MirrorFocusScope::class.java.declaredFields.map { it.name }.toSet(),
    )
    assertEquals(
      setOf("scope", "sequence", "editor", "kind"),
      MirrorFocusEvent::class.java.declaredFields.map { it.name }.toSet(),
    )
  }

  /**
   * The transport gate is one closed admission: no payload, no opener and no
   * credential can pass through it. Production has no way to open it, so a
   * test double is the only transport that ever admits host focus traffic.
   */
  @Test
  fun transportGateIsClosedAndCarriesNothing() {
    assertFalse(MirrorHostFocusTransport.Closed.accepts())
    val methods = MirrorHostFocusTransport::class.java.declaredMethods
      .filterNot { it.isSynthetic }
      .map { it.name to it.parameterCount }
      .toSet()
    assertEquals(setOf("accepts" to 0), methods)
    val opened = MirrorHostFocusTransport { true }
    assertTrue(opened.accepts())
  }

  /**
   * A secure field is never reported editable, so it can never open. The
   * host's contract has no "secure" state: an unclassifiable secure field is
   * `unknown` (or `notEditable`), and a "secure" token is dropped rather than
   * guessed as editable.
   */
  @Test
  fun secureFieldNeverOpens() {
    val harness = Harness()
    assertEquals(MirrorFocusDecision.NONE, harness.send(1, 1, "secure"))
    assertFalse(harness.keyboard.keyboardVisible)
    assertEquals(MirrorFocusDecision.NONE, harness.send(2, 1, "notEditable"))
    assertEquals(MirrorFocusDecision.NONE, harness.send(3, 1, "unknown"))
    assertFalse(harness.keyboard.keyboardVisible)
    assertEquals(MirrorFocusDecision.SHOW_KEYBOARD, harness.send(4, 2))
    harness.keyboard.recordManualHide()
    assertEquals("a secure report never clears Hide", MirrorFocusDecision.NONE, harness.send(5, 2, "secure"))
    assertTrue(harness.keyboard.suppressed)
    assertFalse(harness.keyboard.keyboardVisible)
  }

  /**
   * Retirement is final per connection: a delayed matching subscription (the
   * host's 224 control role, modelled as mount) after retire/reconnect must
   * never re-subscribe or publish an IME intent.
   */
  @Test
  fun retirementIsFinalPerConnection() {
    val harness = Harness()
    assertEquals(MirrorFocusDecision.SHOW_KEYBOARD, harness.send(1, 1))
    harness.keyboard.unmount()
    assertFalse(harness.keyboard.keyboardVisible)
    val published = harness.intents.toList()
    harness.keyboard.mount(harness.scope)
    harness.keyboard.engage()
    assertEquals(MirrorFocusDecision.NONE, harness.send(2, 1))
    assertFalse(harness.keyboard.keyboardVisible)
    harness.keyboard.recordExplicitShow()
    harness.keyboard.recordManualHide()
    assertEquals("nothing publishes after retirement", published, harness.intents)
    // A reconnect is a new connection, so a fresh bridge subscribes normally.
    val reconnected = Harness()
    assertEquals(MirrorFocusDecision.SHOW_KEYBOARD, reconnected.send(1, 1))
  }

  /** Unknown preserves the hidden epoch; only a confirmed distinct epoch clears Hide. */
  @Test
  fun unknownPreservesHiddenEpoch() {
    val harness = Harness()
    assertEquals(MirrorFocusDecision.SHOW_KEYBOARD, harness.send(1, 1))
    harness.keyboard.recordManualHide()
    assertTrue(harness.keyboard.suppressed)
    assertEquals(MirrorFocusDecision.NONE, harness.send(2, 9, "unknown"))
    assertTrue("a bound Hide survives unknown, whatever epoch it names", harness.keyboard.suppressed)
    assertEquals(MirrorFocusDecision.NONE, harness.send(3, 1))
    assertTrue("the same epoch never clears Hide", harness.keyboard.suppressed)
    assertEquals(
      "a confirmed distinct epoch clears Hide",
      MirrorFocusDecision.SHOW_KEYBOARD,
      harness.send(4, 2),
    )
    assertFalse(harness.keyboard.suppressed)
  }

  /** An epoch the host confirmed ended can never be reused to reopen. */
  @Test
  fun endedEpochNeverReopens() {
    val harness = Harness()
    assertEquals(MirrorFocusDecision.SHOW_KEYBOARD, harness.send(1, 7))
    assertEquals(MirrorFocusDecision.HIDE_KEYBOARD, harness.send(2, 7, "notEditable"))
    assertFalse(harness.keyboard.keyboardVisible)
    assertEquals("a reused epoch is not a re-entry", MirrorFocusDecision.NONE, harness.send(3, 7))
    assertFalse(harness.keyboard.keyboardVisible)
    assertEquals("a new epoch is a new lifetime", MirrorFocusDecision.SHOW_KEYBOARD, harness.send(4, 8))
    assertTrue(harness.keyboard.keyboardVisible)
    // A no-identity end still ends the last confirmed epoch.
    val anonymous = Harness()
    assertEquals(MirrorFocusDecision.SHOW_KEYBOARD, anonymous.send(1, 9))
    assertEquals(MirrorFocusDecision.HIDE_KEYBOARD, anonymous.send(2, 0, "notEditable"))
    assertEquals(MirrorFocusDecision.NONE, anonymous.send(3, 9))
    assertEquals(MirrorFocusDecision.SHOW_KEYBOARD, anonymous.send(4, 10))
  }

  /**
   * A confirmed end closes the epoch it names and the last confirmed one, and
   * neither reopens even after an unknown report in between.
   */
  @Test
  fun confirmedEndIsFinalForEveryClosedEpoch() {
    val harness = Harness()
    assertEquals(MirrorFocusDecision.SHOW_KEYBOARD, harness.send(1, 7))
    assertEquals(MirrorFocusDecision.HIDE_KEYBOARD, harness.send(2, 8, "notEditable"))
    assertEquals("the named epoch", MirrorFocusDecision.NONE, harness.send(3, 8))
    assertEquals("the epoch the end implicitly closed", MirrorFocusDecision.NONE, harness.send(4, 7))
    assertEquals(MirrorFocusDecision.NONE, harness.send(5, 7, "unknown"))
    assertEquals(MirrorFocusDecision.NONE, harness.send(6, 7))
    assertEquals("a genuinely new epoch is a re-entry", MirrorFocusDecision.SHOW_KEYBOARD, harness.send(7, 9))
  }

  /** Unknown drops the unconfirmed editor, so a later no-identity end still closes it. */
  @Test
  fun unknownThenNoIdentityEndStillClosesLastEditor() {
    val harness = Harness()
    assertEquals(MirrorFocusDecision.SHOW_KEYBOARD, harness.send(1, 7))
    assertEquals(MirrorFocusDecision.NONE, harness.send(2, 7, "unknown"))
    assertEquals(MirrorFocusDecision.HIDE_KEYBOARD, harness.send(3, 0, "notEditable"))
    assertEquals(MirrorFocusDecision.NONE, harness.send(4, 7))
    assertFalse(harness.keyboard.keyboardVisible)
  }

  /** A boolean in any field is not a number or a name, so the report is dropped. */
  @Test
  fun booleanValuesRejected() {
    val harness = Harness()
    assertEquals(
      MirrorFocusDecision.NONE,
      harness.keyboard.receive(
        mapOf("scope" to true, "seq" to 1, "generation" to 1, "state" to "editable"),
      ),
    )
    assertEquals(
      MirrorFocusDecision.NONE,
      harness.keyboard.receive(
        mapOf("scope" to "session-1", "seq" to 1, "generation" to true, "state" to "editable"),
      ),
    )
    assertEquals(
      MirrorFocusDecision.NONE,
      harness.keyboard.receive(
        mapOf("scope" to "session-1", "seq" to 1, "generation" to 1, "state" to true),
      ),
    )
    assertNull(
      MirrorFocusMessageDecoder.decode(
        """{"scope":"session-1","seq":true,"generation":1,"state":"editable"}""",
      ),
    )
    assertNull(
      MirrorFocusMessageDecoder.decode(
        """{"scope":"session-1","seq":1,"generation":1,"state":true}""",
      ),
    )
    assertFalse(harness.keyboard.keyboardVisible)
  }

  /** org.json keeps the last duplicate; the decoder rejects the ambiguity instead. */
  @Test
  fun duplicateJsonKeysRejected() {
    assertNull(
      MirrorFocusMessageDecoder.decode(
        """{"scope":"session-1","scope":"session-2","seq":1,"generation":1,"state":"editable"}""",
      ),
    )
    assertNull(
      MirrorFocusMessageDecoder.decode(
        """{"scope":"session-1","seq":1,"seq":2,"generation":1,"state":"editable"}""",
      ),
    )
    assertNull(
      MirrorFocusMessageDecoder.decode(
        """{"scope":"session-1","seq":1,"generation":1,"state":"editable","state":"unknown"}""",
      ),
    )
    // Escaped spellings of one key are the same key.
    assertNull(
      MirrorFocusMessageDecoder.decode(
        """{"scope":"session-1","\u0073eq":1,"seq":2,"generation":1,"state":"editable"}""",
      ),
    )
    // A nested extra field is not ours to interpret; the four fields decide.
    assertEquals(
      MirrorFocusMessage("session-1", 1uL, 1uL, MirrorFocusKind.EDITABLE),
      MirrorFocusMessageDecoder.decode(
        """{"scope":"session-1","seq":1,"generation":1,"state":"editable","extra":{"a":1,"b":2}}""",
      ),
    )
  }

  /**
   * Marker/subscription controls are host-lane wire roles. This lane binds no
   * kind for them, so a control-shaped payload is never a focus report and can
   * never activate, alone or ambiguous.
   */
  @Test
  fun controlPayloadsStayInert() {
    val harness = Harness()
    assertEquals(MirrorFocusDecision.NONE, harness.keyboard.receive(mapOf("marker" to true)))
    assertEquals(MirrorFocusDecision.NONE, harness.keyboard.receive(mapOf("subscription" to true)))
    assertEquals(
      MirrorFocusDecision.NONE,
      harness.keyboard.receive(mapOf("marker" to true, "subscription" to true)),
    )
    assertFalse(harness.keyboard.keyboardVisible)
  }
}
