package expo.modules.appsharemirror

import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.lang.management.ManagementFactory

/**
 * The per-sample path allocates nothing: a pinch sample and a surface
 * transform cost the same at the first sample and after a minute of pinching.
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
    assumeTrue("no thread allocation counter on this JVM", perSample != null)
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
    assumeTrue("no thread allocation counter on this JVM", perSample != null)
    assertTrue(
      "a transform sample allocated ${perSample} bytes; it must write fields only",
      perSample!! < 8.0,
    )
  }

  /**
   * The composed per-sample path the view drives: the stroke steps the model,
   * the coalescer keeps one frame action, and the frame that runs applies the
   * newest state through the change gate. Every fourth sample is one display
   * frame, so the loop also covers the coalescer's offer/frame bookkeeping.
   */
  @Test
  fun aCoalescedPinchFrameAllocatesNothing() {
    val stroke = stroke()
    val coalescer = MirrorFrameCoalescer<Runnable>()
    val target = object : MirrorTransformTarget {
      override fun draw(transform: MirrorSurfaceTransform) = Unit
      override fun invalidate() = Unit
    }
    val driver = MirrorTransformDriver(target)
    val apply = Runnable {
      driver.apply(pane, picture, stroke.zoom, stroke.panX, stroke.panY, 3.0f)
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
    assumeTrue("no thread allocation counter on this JVM", perSample != null)
    assertTrue(
      "a coalesced pinch sample allocated ${perSample} bytes; the model and the frame must reuse their state",
      perSample!! < 8.0,
    )
  }
}
