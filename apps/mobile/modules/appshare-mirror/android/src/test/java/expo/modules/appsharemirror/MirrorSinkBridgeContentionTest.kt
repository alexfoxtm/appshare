package expo.modules.appsharemirror

import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import kotlin.concurrent.thread
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The bridge monitor orders share ownership and the render sequence; it is not
 * the media fence. One submit can run for a whole Annex B conversion, so a
 * main-thread readiness callback and a reconcile must not wait behind it.
 *
 * A fake sink parks inside `submit` on a latch, which holds the contention
 * window open for as long as needed. A second thread then replaces the share
 * and delivers a render for the replacement. Completion is decided by latches,
 * never by a sleep: the second thread can only finish if the bridge released
 * its monitor before calling the sink.
 */
class MirrorSinkBridgeContentionTest {
  @Test
  fun mainRenderAndShareReplacementDoNotWaitBehindAnInFlightSubmit() {
    val sink = ParkingSink()
    var current: String? = "g1"
    val accepted = Collections.synchronizedList(mutableListOf<Long>())
    val bridge = MirrorSinkBridge(
      sink = sink,
      currentGrant = { current },
      accept = { _, _, sequence -> accepted += sequence },
    )
    bridge.reconcile { current }
    val firstShare = requireNotNull(sink.share)

    val submitted = AtomicReference<Boolean?>(null)
    val submitter = thread(name = "io-submit") {
      submitted.set(bridge.inbound("g1", MirrorWireKind.FRAME, byteArrayOf(1), isKeyframe = true))
    }
    assertTrue("the submit reached the sink", sink.enteredSubmit.await(5, TimeUnit.SECONDS))

    val mainDone = CountDownLatch(1)
    val main = thread(name = "main-render") {
      try {
        current = "g2"
        bridge.reconcile { current }
        sink.onRendered!!.deliver(
          MirrorRendered(
            share = requireNotNull(sink.share),
            attachment = Any(),
            size = MirrorGeometry.Size(8.0, 8.0),
            ingressGeneration = 0,
            isCurrent = { true },
          ),
        )
      } finally {
        mainDone.countDown()
      }
    }

    try {
      assertTrue(
        "main-thread render and share replacement complete while the submit is in flight",
        mainDone.await(5, TimeUnit.SECONDS),
      )
    } finally {
      sink.releaseSubmit.countDown()
      submitter.join(5_000)
      main.join(5_000)
    }

    assertSame("the in-flight packet kept its original share identity", firstShare, sink.submittedIdentity)
    val replacement = requireNotNull(sink.share)
    assertNotSame("the replacement share is a new identity", firstShare, replacement)
    assertFalse(
      "a packet whose share retired mid-submit is refused at the sink fence",
      submitted.get()!!,
    )
    assertTrue("only the replacement is bound", bridge.isBound("g2") && !bridge.isBound("g1"))
    assertEquals("the render for the replacement was accepted once", listOf(1L), accepted.toList())
  }

  private class ParkingSink : MirrorSink {
    override val attachmentLedger = MirrorAttachmentLedger()

    @Volatile var share: Any? = null
    @Volatile var submittedIdentity: Any? = null
    val enteredSubmit = CountDownLatch(1)
    val releaseSubmit = CountDownLatch(1)

    override fun beginShare(share: Any) {
      this.share = share
    }

    override fun endShare(share: Any): Boolean {
      if (this.share !== share) return false
      this.share = null
      return true
    }

    override fun submit(share: Any, kind: MirrorWireKind, payload: ByteArray, keyframe: Boolean?): Boolean {
      submittedIdentity = share
      enteredSubmit.countDown()
      releaseSubmit.await()
      // The sink owns the share fence: a packet whose share retired while it
      // was in flight is never applied to the replacement.
      return this.share === share
    }

    override fun shutdown(onReleased: ((Boolean) -> Unit)?): Boolean = true
    override var onRendered: MirrorRenderObserver? = null
    override var onKeyframeRequest: (() -> Unit)? = null
    override var onTerminalError: ((MirrorDecoderError) -> Unit)? = null
  }
}
