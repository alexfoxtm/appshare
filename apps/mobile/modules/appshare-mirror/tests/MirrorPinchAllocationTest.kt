package expo.modules.appsharemirror

import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.lang.management.ManagementFactory

/**
 * The per-sample path allocates no per-sample state: a pinch sample, a
 * surface transform and the composed frame path cost the same at the first
 * sample and after a minute of pinching.
 *
 * "No per-sample state" is the honest claim, not "zero bytes": this JVM's
 * thread counter reads a small constant even for a loop that allocates
 * nothing, so an exact 0 is not observable. The bounds are a few bytes per
 * sample, while one small object per sample (a Point, a boxed value: tens of
 * bytes) would break them. The counter is required: a JVM that cannot
 * measure allocations fails the test instead of skipping it, because a
 * skipped test substantiates nothing.
 *
 * This is the harness's test, not the module's: the Android unit-test
 * classpath has no java.lang.management. tests/run-android.sh runs it on a
 * plain JVM, where ThreadMXBean can count allocations.
 */
class MirrorPinchAllocationTest {
  private val pane = MirrorGeometry.Size(400.0, 800.0)
  private val picture = MirrorGeometry.Size(1440.0, 900.0)
  private val ceiling = MirrorGeometry.maxZoom(MirrorGeometry.coverZoom(pane, picture))

  private fun stroke() = MirrorPinchStroke(
    pane = pane,
    picture = picture,
    ceiling = ceiling,
    startZoom = MirrorGeometry.MIN_ZOOM,
    startPan = MirrorGeometry.Point.ZERO,
    spacing = 40.0,
    mid = MirrorGeometry.Point(200.0, 400.0),
  )

  /**
   * Bytes allocated by this thread so far, or null when the JVM cannot say.
   * The measurement itself happens outside the measured loop.
   */
  private fun allocatedBytes(): Long? {
    val bean = ManagementFactory.getThreadMXBean() as? com.sun.management.ThreadMXBean
      ?: return null
    if (!bean.isThreadAllocatedMemorySupported) return null
    bean.isThreadAllocatedMemoryEnabled = true
    return bean.getThreadAllocatedBytes(Thread.currentThread().id)
  }

  /**
   * Runs [sample] twice - a warmup and a measured window - and returns the
   * bytes allocated per call in the measured window. No argument is passed:
   * a lambda with a primitive parameter would box it and measure the harness
   * instead of the code under test.
   */
  private fun bytesPerSample(count: Int, sample: () -> Unit): Double? {
    repeat(2_000) { sample() }
    val start = allocatedBytes() ?: return null
    repeat(count) { sample() }
    val end = allocatedBytes() ?: return null
    return (end - start).toDouble() / count
  }

  @Test
  fun aPinchSampleAllocatesNothing() {
    val stroke = stroke()
    var spacing = 40.0
    val perSample = bytesPerSample(20_000) {
      spacing += 0.01
      stroke.sample(spacing, 200.0 + spacing, 400.0)
    }
    assertNotNull(
      "this harness needs a JVM with thread allocation counting (com.sun.management.ThreadMXBean)",
      perSample,
    )
    assertTrue(
      "a pinch sample allocated ${perSample} bytes; it must reuse its state",
      perSample!! < 8.0,
    )
  }

  @Test
  fun aSurfaceTransformAllocatesNothing() {
    val transform = MirrorSurfaceTransform()
    var zoom = 1.0
    val perSample = bytesPerSample(20_000) {
      zoom += 0.0001
      transform.compute(pane, picture, zoom, 3.0, -2.0, 3.0f)
    }
    assertNotNull(
      "this harness needs a JVM with thread allocation counting (com.sun.management.ThreadMXBean)",
      perSample,
    )
    assertTrue(
      "a transform sample allocated ${perSample} bytes; it must write fields only",
      perSample!! < 8.0,
    )
  }

  /**
   * The composed per-sample path the view drives: the stroke steps the model,
   * the coalescer keeps one frame action, and the frame that runs reads the
   * pan the way the view does (its `pan` property builds one Point) and
   * applies the newest state through the change gate. Every fourth sample is
   * one display frame, so the loop also covers the coalescer's offer/frame
   * bookkeeping.
   *
   * Two small objects per frame is the ceiling this asserts: the coalescer's
   * token is returned as a boxed Long (one per display frame) and the pan
   * property builds one Point per display frame - 4 samples a frame, so at
   * most (24 + 32) / 4 = 14 bytes per sample. A per-sample object would add at
   * least 24 and break the 16-byte bound; the old per-sample Point is exactly
   * that regression.
   */
  @Test
  fun theCoalescedFrameAllocatesNothingPerSample() {
    val stroke = stroke()
    val coalescer = MirrorFrameCoalescer<Runnable>()
    val target = object : MirrorTransformTarget {
      override fun draw(transform: MirrorSurfaceTransform) = Unit
      override fun invalidate() = Unit
    }
    val driver = MirrorTransformDriver(target)
    val apply = Runnable {
      val pan = stroke.pan
      driver.apply(pane, picture, stroke.zoom, pan.x, pan.y, 3.0f)
    }
    var spacing = 40.0
    var token = 0L
    var sinceFrame = 0
    val perSample = bytesPerSample(20_000) {
      spacing += 0.01
      stroke.sample(spacing, 200.0 + spacing, 400.0)
      val offered = coalescer.offer(apply)
      if (offered != null) token = offered
      sinceFrame += 1
      if (sinceFrame == 4) {
        sinceFrame = 0
        val action = coalescer.frame(token)
        token = 0L
        action?.run()
      }
    }
    assertNotNull(
      "this harness needs a JVM with thread allocation counting (com.sun.management.ThreadMXBean)",
      perSample,
    )
    assertTrue(
      "a coalesced pinch sample allocated ${perSample} bytes; at most the frame's token and Point may",
      perSample!! < 16.0,
    )
  }
}
