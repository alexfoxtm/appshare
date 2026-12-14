package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs
import kotlin.math.hypot

/**
 * Standalone JVM fixture for the Zoom Spec line "handle the gesture in the
 * native Android layer with ScaleGestureDetector".
 *
 * It models AOSP ScaleGestureDetector's two-finger focus/span/scale arithmetic
 * (no quick-scale, no stylus anchored mode) and feeds the same synthetic touch
 * sequence to it and to the reviewed [MirrorTwoFingerGesture] +
 * [MirrorPinchStroke] path, which steps [MirrorFocalZoom]. It reports focal
 * drift (where the source point under the fingers lands versus where the
 * fingers are) and the scale each path applies.
 *
 * The AOSP model follows `android.view.ScaleGestureDetector.onTouchEvent`
 * (AOSP main, `core/java/android/view/ScaleGestureDetector.java`; the public
 * API is also in the android-36 android.jar):
 *  - focus = mean of the active pointers;
 *  - spanX = 2 * average |x - focus|, spanY likewise,
 *    span = hypot(spanX, spanY) - for two fingers, their distance;
 *  - a scale begins when span >= minSpan and
 *    |span - spanAtLastConfigChange| > spanSlop;
 *  - scaleFactor = currSpan / prevSpan, prevSpan advances after every event
 *    the listener accepts (onScale returns true);
 *  - pointer down/up re-baselines the span; a lift ends the scale.
 *
 * spanSlop is 2 * ViewConfiguration touch slop (16 dp at the usual 8 dp);
 * minSpan is config_minScalingSpan (27 mm => ~170 dp, 32 mm on sw600dp).
 *
 * Everything is in dp: the view converts MotionEvent pixels by its density
 * before the classifier sees them.
 *
 * Run with the Gradle-cached toolchain (no Android SDK, no Gradle binary):
 *   java -cp <kotlin-compiler-embeddable-2.2.21.jar> \
 *     org.jetbrains.kotlin.cli.jvm.K2JVMCompiler -no-stdlib -no-reflect \
 *     -jvm-target 17 -classpath <kotlin-stdlib:junit:hamcrest> -d <out> \
 *     android/src/main/java/expo/modules/appsharemirror/MirrorGeometry.kt \
 *     android/src/main/java/expo/modules/appsharemirror/MirrorFocalZoom.kt \
 *     android/src/main/java/expo/modules/appsharemirror/MirrorPinch.kt \
 *     tests/ScaleDetectorAssessment.kt
 *   java -cp <out>:<kotlin-stdlib.jar> expo.modules.appsharemirror.ScaleDetectorAssessment
 *   java -cp <out>:<kotlin-stdlib:junit:hamcrest> org.junit.runner.JUnitCore \
 *     expo.modules.appsharemirror.ScaleDetectorAssessmentTest
 */
data class Pt(val x: Double, val y: Double)

/** One MotionEvent of a two-finger stream, as the view would receive it. */
sealed interface Touch {
  data class Down(val p: Pt) : Touch
  data class SecondDown(val first: Pt, val second: Pt) : Touch
  data class Move(val first: Pt, val second: Pt) : Touch
  data class SingleMove(val p: Pt) : Touch
  data class Lift(val index: Int) : Touch
  data object AllUp : Touch
}

/**
 * AOSP ScaleGestureDetector's contract for two fingers, reduced to the fields
 * the Zoom Spec would consume: focusX/Y and scaleFactor (plus span history).
 * This is a model, not the Android class: on a plain JVM android.jar is stubs.
 */
class AospScaleDetectorModel(
  private val spanSlop: Double,
  private val minSpan: Double,
) {
  sealed interface Event {
    data class Begin(val focus: Pt, val span: Double) : Event
    data class Scale(val focus: Pt, val factor: Double, val span: Double) : Event
    data object End : Event
  }

  private val pointers = ArrayList<Pt>(2)
  private var inProgress = false
  private var previousSpan = 0.0
  private var currentSpan = 0.0
  private var initialSpan = 0.0

  var focus = Pt(0.0, 0.0)
    private set
  val events = ArrayList<Event>()

  fun feed(touch: Touch) {
    when (touch) {
      is Touch.Down -> {
        pointers.clear()
        pointers.add(touch.p)
        focus = touch.p
        if (inProgress) {
          events.add(Event.End)
          inProgress = false
        }
        previousSpan = 0.0
        currentSpan = 0.0
        initialSpan = 0.0
      }
      is Touch.SecondDown -> {
        // ACTION_POINTER_DOWN is a config change: end any scale, re-baseline.
        pointers.clear()
        pointers.add(touch.first)
        pointers.add(touch.second)
        val span = span()
        focus = average()
        if (inProgress) {
          events.add(Event.End)
          inProgress = false
        }
        previousSpan = span
        currentSpan = span
        initialSpan = span
      }
      is Touch.Move -> {
        pointers[0] = touch.first
        pointers[1] = touch.second
        move()
      }
      is Touch.SingleMove -> {
        pointers[0] = touch.p
        move()
      }
      is Touch.Lift -> {
        // ACTION_POINTER_UP still carries the lifted pointer; focus and span
        // exclude it, then it is gone.
        pointers.removeAt(touch.index)
        focus = average()
        val span = if (pointers.size < 2) 0.0 else span()
        if (inProgress) {
          events.add(Event.End)
          inProgress = false
        }
        previousSpan = span
        currentSpan = span
        initialSpan = span
      }
      Touch.AllUp -> {
        if (inProgress) {
          events.add(Event.End)
          inProgress = false
        }
        pointers.clear()
        initialSpan = 0.0
      }
    }
  }

  private fun move() {
    val span = span()
    focus = average()
    if (inProgress && span < minSpan) {
      events.add(Event.End)
      inProgress = false
      initialSpan = span
    }
    if (!inProgress && span >= minSpan && abs(span - initialSpan) > spanSlop) {
      previousSpan = span
      currentSpan = span
      inProgress = true
      events.add(Event.Begin(focus, span))
    }
    currentSpan = span
    if (inProgress) {
      val factor = if (previousSpan > 0.0) currentSpan / previousSpan else 1.0
      events.add(Event.Scale(focus, factor, span))
      previousSpan = currentSpan
    }
  }

  private fun span(): Double {
    if (pointers.size < 2) return 0.0
    val focus = average()
    var sumX = 0.0
    var sumY = 0.0
    for (p in pointers) {
      sumX += abs(p.x - focus.x)
      sumY += abs(p.y - focus.y)
    }
    val count = pointers.size.toDouble()
    return hypot(sumX / count * 2.0, sumY / count * 2.0)
  }

  private fun average(): Pt {
    if (pointers.isEmpty()) return Pt(0.0, 0.0)
    var x = 0.0
    var y = 0.0
    for (p in pointers) {
      x += p.x
      y += p.y
    }
    return Pt(x / pointers.size, y / pointers.size)
  }
}

/**
 * What an app would do with the detector: scale the [MirrorFocalZoom] state by
 * scaleFactor. [panWithFocus] also translates by the focus delta first - which
 * is exactly the reviewed stroke's step - while the focus-only variant is the
 * literal "use focusX/Y and scaleFactor" integration.
 */
class AospConsumer(
  private val ctx: MirrorFocalZoom.Context,
  private val panWithFocus: Boolean,
) {
  data class Step(
    val fromFocus: Pt,
    val toFocus: Pt,
    val before: MirrorFocalZoom.State,
    val after: MirrorFocalZoom.State,
  )

  var state = MirrorFocalZoom.State(MirrorGeometry.MIN_ZOOM, MirrorFocalZoom.Point(0.0, 0.0))
    private set
  var rawScale = 1.0
    private set
  val steps = ArrayList<Step>()
  private var lastFocus: Pt? = null

  fun onEvent(event: AospScaleDetectorModel.Event) {
    when (event) {
      is AospScaleDetectorModel.Event.Begin -> lastFocus = event.focus
      is AospScaleDetectorModel.Event.Scale -> {
        val from = lastFocus ?: event.focus
        // Focus-only: the literal integration, zoom around the focus the
        // detector reports now. With pan: translate by the focus delta first
        // and zoom around the new focus - the reviewed stroke's step, which
        // [MirrorFocalZoom.step] spells as focal = old, pan = new - old.
        val focal = if (panWithFocus) {
          MirrorFocalZoom.Point(from.x, from.y)
        } else {
          MirrorFocalZoom.Point(event.focus.x, event.focus.y)
        }
        val pan = if (panWithFocus) {
          MirrorFocalZoom.Point(event.focus.x - from.x, event.focus.y - from.y)
        } else {
          MirrorFocalZoom.Point(0.0, 0.0)
        }
        val before = state
        state = MirrorFocalZoom.step(state, focal, event.factor, pan, ctx)
        rawScale *= event.factor
        steps.add(Step(from, event.focus, before, state))
        lastFocus = event.focus
      }
      AospScaleDetectorModel.Event.End -> Unit
    }
  }
}

/**
 * The view's pinch path, reduced to the pure classes: the stroke starts at the
 * second finger's landing baseline and the classifying move already zooms from
 * it ([MirrorPinchStroke]); a re-landing re-baselines without replaying spread.
 */
internal class MirrorPinchPathModel(
  private val slop: Double = ScaleDetectorAssessment.TOUCH_SLOP_DP,
  private val pane: MirrorGeometry.Size = MirrorGeometry.Size(400.0, 800.0),
  private val picture: MirrorGeometry.Size = MirrorGeometry.Size(800.0, 1600.0),
) {
  data class Step(
    val fromMid: Pt,
    val toMid: Pt,
    val before: MirrorFocalZoom.State,
    val after: MirrorFocalZoom.State,
  )

  private val ceiling = MirrorGeometry.maxZoom(MirrorGeometry.coverZoom(pane, picture))
  private val classifier = MirrorTwoFingerGesture(slop, pinchEnabled = true)
  private var stroke: MirrorPinchStroke? = null
  private var landingSpacing = 0.0
  private var landingMid = MirrorGeometry.Point.ZERO
  private var strokeLastMid = MirrorGeometry.Point.ZERO

  var mode = MirrorTwoFingerGesture.Mode.UNDECIDED
    private set
  var zoom = MirrorGeometry.MIN_ZOOM
    private set
  var pan = MirrorGeometry.Point.ZERO
    private set
  val steps = ArrayList<Step>()

  fun rebaseline(first: Pt, second: Pt) {
    landingSpacing = hypot(second.x - first.x, second.y - first.y)
    landingMid = MirrorGeometry.Point((first.x + second.x) / 2.0, (first.y + second.y) / 2.0)
    strokeLastMid = landingMid
    classifier.rebaseline(landingSpacing, landingMid)
    stroke?.rebaseline(landingSpacing, landingMid)
  }

  fun move(first: Pt, second: Pt) {
    val spacing = hypot(second.x - first.x, second.y - first.y)
    val mid = MirrorGeometry.Point((first.x + second.x) / 2.0, (first.y + second.y) / 2.0)
    when (mode) {
      MirrorTwoFingerGesture.Mode.UNDECIDED -> {
        val decision = classifier.sample(spacing, mid)
        if (decision == MirrorTwoFingerGesture.Mode.PINCH) {
          mode = MirrorTwoFingerGesture.Mode.PINCH
          stroke = MirrorPinchStroke(pane, picture, ceiling, zoom, pan, landingSpacing, landingMid)
          apply(spacing, mid)
        } else if (decision == MirrorTwoFingerGesture.Mode.SCROLL) {
          mode = MirrorTwoFingerGesture.Mode.SCROLL
        }
      }
      MirrorTwoFingerGesture.Mode.PINCH -> apply(spacing, mid)
      MirrorTwoFingerGesture.Mode.SCROLL -> Unit
    }
  }

  private fun apply(spacing: Double, mid: MirrorGeometry.Point) {
    val current = stroke ?: return
    val before = MirrorFocalZoom.State(zoom, MirrorFocalZoom.Point(pan.x, pan.y))
    if (!current.sample(spacing, mid)) return
    zoom = current.zoom
    pan = current.pan
    steps.add(
      Step(
        Pt(strokeLastMid.x, strokeLastMid.y),
        Pt(mid.x, mid.y),
        before,
        MirrorFocalZoom.State(zoom, MirrorFocalZoom.Point(pan.x, pan.y)),
      ),
    )
    strokeLastMid = mid
  }
}

object ScaleDetectorAssessment {
  /** The view's touch slop in dp (ViewConfiguration.scaledTouchSlop / density). */
  const val TOUCH_SLOP_DP = 8.0

  /** ScaleGestureDetector's span slop: 2 * touch slop. */
  const val SPAN_SLOP_DP = TOUCH_SLOP_DP * 2.0

  /** config_minScalingSpan = 27 mm (32 mm on sw600dp), in dp. */
  const val MIN_SPAN_DP = 27.0 / 25.4 * 160.0

  val CONTEXT = MirrorFocalZoom.Context(
    view = MirrorFocalZoom.Size(400.0, 800.0),
    content = MirrorFocalZoom.Size(800.0, 1600.0),
    baseScale = 0.5,
    maxScale = 5.0,
  )

  data class Scenario(val name: String, val touches: List<Touch>)

  internal data class Outcome(
    val name: String,
    val oursMode: MirrorTwoFingerGesture.Mode,
    val oursZoom: Double,
    val oursPan: MirrorGeometry.Point,
    val oursSteps: Int,
    val oursMaxDrift: Double,
    val oursDriftSamples: Int,
    val oursEndDrift: Double,
    val aospBegins: Int,
    val aospScales: Int,
    val aospRawScale: Double,
    val focusOnlyZoom: Double,
    val focusOnlyMaxDrift: Double,
    val focusOnlyDriftSamples: Int,
    val focusOnlyEndDrift: Double,
    val focusPanZoom: Double,
    val focusPanMaxDrift: Double,
    val focusPanDriftSamples: Int,
    val focusPanEndDrift: Double,
  ) {
    private fun metric(value: Double): String = if (value.isFinite()) "%.4f".format(value) else "n/a"

    fun render(): String = buildString {
      appendLine("== $name ==")
      appendLine(
        "  ours   : mode=%-8s steps=%2d zoom=%.4f pan=(%.1f, %.1f) maxDrift=%s (%d) endDrift=%s"
          .format(
            oursMode, oursSteps, oursZoom, oursPan.x, oursPan.y,
            metric(oursMaxDrift), oursDriftSamples, metric(oursEndDrift),
          ),
      )
      appendLine(
        "  aosp   : begins=%d scales=%2d rawScale=%.4f".format(aospBegins, aospScales, aospRawScale),
      )
      appendLine(
        "  focus  : zoom=%.4f maxDrift=%s (%d) endDrift=%s"
          .format(
            focusOnlyZoom, metric(focusOnlyMaxDrift), focusOnlyDriftSamples,
            metric(focusOnlyEndDrift),
          ),
      )
      appendLine(
        "  f+pan  : zoom=%.4f maxDrift=%s (%d) endDrift=%s"
          .format(
            focusPanZoom, metric(focusPanMaxDrift), focusPanDriftSamples,
            metric(focusPanEndDrift),
          ),
      )
      append("  scaleDelta: focus-only %+.1f%%, focus+pan %+.1f%% vs ours"
        .format(
          (focusOnlyZoom / oursZoom - 1.0) * 100.0,
          (focusPanZoom / oursZoom - 1.0) * 100.0,
        )
      )
    }
  }

  fun scenarios(): List<Scenario> = listOf(
    symmetricPinch("pinchFrom120", startSpacing = 120.0),
    symmetricPinch("pinchFrom200", startSpacing = 200.0),
    pinchWhileTranslating(),
    twoFingerPan(),
    twoFingerPanWithJitter(),
    staggeredReLand(),
    equalSpreadAndTravel(),
  )

  internal fun run(scenario: Scenario): Outcome {
    val aosp = AospScaleDetectorModel(SPAN_SLOP_DP, MIN_SPAN_DP)
    val ours = MirrorPinchPathModel()
    var landedMid: Pt? = null
    var finalMid = Pt(0.0, 0.0)

    for (touch in scenario.touches) {
      aosp.feed(touch)
      when (touch) {
        is Touch.SecondDown -> {
          ours.rebaseline(touch.first, touch.second)
          if (landedMid == null) landedMid = midpoint(touch.first, touch.second)
          finalMid = midpoint(touch.first, touch.second)
        }
        is Touch.Move -> {
          ours.move(touch.first, touch.second)
          finalMid = midpoint(touch.first, touch.second)
        }
        else -> Unit
      }
    }

    val focusOnly = AospConsumer(CONTEXT, panWithFocus = false)
    val focusPan = AospConsumer(CONTEXT, panWithFocus = true)
    for (event in aosp.events) {
      focusOnly.onEvent(event)
      focusPan.onEvent(event)
    }

    val oursDrifts = ours.steps.mapNotNull { step ->
      focalDrift(step.fromMid, step.toMid, step.before, step.after, CONTEXT).takeIf { it.isFinite() }
    }
    val focusOnlyDrifts = focusOnly.steps.mapNotNull { step ->
      focalDrift(step.fromFocus, step.toFocus, step.before, step.after, CONTEXT).takeIf { it.isFinite() }
    }
    val focusPanDrifts = focusPan.steps.mapNotNull { step ->
      focalDrift(step.fromFocus, step.toFocus, step.before, step.after, CONTEXT).takeIf { it.isFinite() }
    }
    val anchor = landedMid ?: Pt(0.0, 0.0)
    val oursFinal = MirrorFocalZoom.State(
      ours.zoom,
      MirrorFocalZoom.Point(ours.pan.x, ours.pan.y),
    )

    return Outcome(
      name = scenario.name,
      oursMode = ours.mode,
      oursZoom = ours.zoom,
      oursPan = ours.pan,
      oursSteps = ours.steps.size,
      oursMaxDrift = oursDrifts.maxOrNull() ?: Double.NaN,
      oursDriftSamples = oursDrifts.size,
      oursEndDrift = if (ours.steps.isEmpty()) {
        Double.NaN
      } else {
        endDrift(anchor, finalMid, oursFinal, CONTEXT)
      },
      aospBegins = aosp.events.count { it is AospScaleDetectorModel.Event.Begin },
      aospScales = aosp.events.count { it is AospScaleDetectorModel.Event.Scale },
      aospRawScale = focusOnly.rawScale,
      focusOnlyZoom = focusOnly.state.gestureZoom,
      focusOnlyMaxDrift = focusOnlyDrifts.maxOrNull() ?: Double.NaN,
      focusOnlyDriftSamples = focusOnlyDrifts.size,
      focusOnlyEndDrift = if (focusOnly.steps.isEmpty()) {
        Double.NaN
      } else {
        endDrift(anchor, finalMid, focusOnly.state, CONTEXT)
      },
      focusPanZoom = focusPan.state.gestureZoom,
      focusPanMaxDrift = focusPanDrifts.maxOrNull() ?: Double.NaN,
      focusPanDriftSamples = focusPanDrifts.size,
      focusPanEndDrift = if (focusPan.steps.isEmpty()) {
        Double.NaN
      } else {
        endDrift(anchor, finalMid, focusPan.state, CONTEXT)
      },
    )
  }

  @JvmStatic
  fun main(args: Array<String>) {
    println(
      "ScaleGestureDetector assessment: spanSlop=%.2f dp, minSpan=%.2f dp, touchSlop=%.2f dp"
        .format(SPAN_SLOP_DP, MIN_SPAN_DP, TOUCH_SLOP_DP),
    )
    for (scenario in scenarios()) println(run(scenario).render())
  }

  // MARK: - Scenarios

  /** Both fingers spread symmetrically: the midpoint never moves. */
  private fun symmetricPinch(name: String, startSpacing: Double): Scenario = Scenario(
    name,
    buildList {
      val mid = 200.0
      add(Touch.Down(Pt(mid - startSpacing / 2.0, 400.0)))
      add(
        Touch.SecondDown(
          Pt(mid - startSpacing / 2.0, 400.0),
          Pt(mid + startSpacing / 2.0, 400.0),
        ),
      )
      var spacing = startSpacing
      repeat(40) {
        spacing += 5.0
        add(Touch.Move(Pt(mid - spacing / 2.0, 400.0), Pt(mid + spacing / 2.0, 400.0)))
      }
      add(Touch.AllUp)
    },
  )

  /** The fingers spread faster than the midpoint moves: a clear pinch. */
  private fun pinchWhileTranslating(): Scenario = Scenario(
    "pinchWhileTranslating",
    buildList {
      var spacing = 200.0
      var midX = 200.0
      var midY = 400.0
      add(Touch.Down(Pt(midX - spacing / 2.0, midY)))
      add(
        Touch.SecondDown(
          Pt(midX - spacing / 2.0, midY),
          Pt(midX + spacing / 2.0, midY),
        ),
      )
      repeat(20) {
        spacing += 12.0
        midX += 6.0
        midY += 6.0
        add(Touch.Move(Pt(midX - spacing / 2.0, midY), Pt(midX + spacing / 2.0, midY)))
      }
      add(Touch.AllUp)
    },
  )

  /** A plain two-finger scroll: spacing constant, midpoint travels. */
  private fun twoFingerPan(): Scenario = Scenario(
    "twoFingerPan",
    buildList {
      add(Touch.Down(Pt(100.0, 400.0)))
      add(Touch.SecondDown(Pt(100.0, 400.0), Pt(300.0, 400.0)))
      repeat(20) { index ->
        val shift = 10.0 * (index + 1)
        add(Touch.Move(Pt(100.0 + shift, 400.0), Pt(300.0 + shift, 400.0)))
      }
      add(Touch.AllUp)
    },
  )

  /** The same scroll, with the few dp of spacing jitter real fingers have. */
  private fun twoFingerPanWithJitter(): Scenario = Scenario(
    "twoFingerPanWithJitter",
    buildList {
      add(Touch.Down(Pt(100.0, 400.0)))
      add(Touch.SecondDown(Pt(100.0, 400.0), Pt(300.0, 400.0)))
      repeat(20) { index ->
        val spacing = 200.0 + (index + 1)
        val shift = 10.0 * (index + 1)
        add(
          Touch.Move(
            Pt(200.0 + shift - spacing / 2.0, 400.0),
            Pt(200.0 + shift + spacing / 2.0, 400.0),
          ),
        )
      }
      add(Touch.AllUp)
    },
  )

  /** One finger lifts and lands again mid-pinch. */
  private fun staggeredReLand(): Scenario = Scenario(
    "staggeredReLand",
    buildList {
      var spacing = 200.0
      add(Touch.Down(Pt(100.0, 400.0)))
      add(Touch.SecondDown(Pt(100.0, 400.0), Pt(300.0, 400.0)))
      repeat(6) {
        spacing += 10.0
        add(Touch.Move(Pt(200.0 - spacing / 2.0, 400.0), Pt(200.0 + spacing / 2.0, 400.0)))
      }
      add(Touch.Lift(1))
      add(Touch.SingleMove(Pt(200.0 - spacing / 2.0, 400.0)))
      add(
        Touch.SecondDown(
          Pt(200.0 - spacing / 2.0, 400.0),
          Pt(200.0 + spacing / 2.0, 400.0),
        ),
      )
      repeat(4) {
        spacing += 10.0
        add(Touch.Move(Pt(200.0 - spacing / 2.0, 400.0), Pt(200.0 + spacing / 2.0, 400.0)))
      }
      add(Touch.AllUp)
    },
  )

  /** Spread and midpoint travel grow by the same amount on every move. */
  private fun equalSpreadAndTravel(): Scenario = Scenario(
    "equalSpreadAndTravel",
    buildList {
      var spacing = 200.0
      var midX = 200.0
      add(Touch.Down(Pt(midX - spacing / 2.0, 400.0)))
      add(
        Touch.SecondDown(
          Pt(midX - spacing / 2.0, 400.0),
          Pt(midX + spacing / 2.0, 400.0),
        ),
      )
      repeat(10) {
        spacing += 8.0
        midX += 8.0
        add(Touch.Move(Pt(midX - spacing / 2.0, 400.0), Pt(midX + spacing / 2.0, 400.0)))
      }
      add(Touch.AllUp)
    },
  )

  // MARK: - Drift

  /**
   * Distance between where the source point under [fromMid] lands after the
   * step and [toMid]. Only defined while both states are strictly inside the
   * zoom and pan limits: at a limit the anchor cannot hold for either path.
   */
  private fun focalDrift(
    fromMid: Pt,
    toMid: Pt,
    before: MirrorFocalZoom.State,
    after: MirrorFocalZoom.State,
    ctx: MirrorFocalZoom.Context,
  ): Double {
    if (!strictlyInside(before, ctx) || !strictlyInside(after, ctx)) return Double.NaN
    val fraction = MirrorFocalZoom.inverse(
      MirrorFocalZoom.Point(fromMid.x, fromMid.y), before, ctx,
    ) ?: return Double.NaN
    val landed = MirrorFocalZoom.forward(fraction, after, ctx) ?: return Double.NaN
    return hypot(landed.x - toMid.x, landed.y - toMid.y)
  }

  /** Where the source point under the landing midpoint ends up versus the final midpoint. */
  private fun endDrift(
    landingMid: Pt,
    finalMid: Pt,
    final: MirrorFocalZoom.State,
    ctx: MirrorFocalZoom.Context,
  ): Double {
    val initial = MirrorFocalZoom.State(
      MirrorGeometry.MIN_ZOOM,
      MirrorFocalZoom.Point(0.0, 0.0),
    )
    val fraction = MirrorFocalZoom.inverse(
      MirrorFocalZoom.Point(landingMid.x, landingMid.y), initial, ctx,
    ) ?: return Double.NaN
    val landed = MirrorFocalZoom.forward(fraction, final, ctx) ?: return Double.NaN
    return hypot(landed.x - finalMid.x, landed.y - finalMid.y)
  }

  private fun strictlyInside(state: MirrorFocalZoom.State, ctx: MirrorFocalZoom.Context): Boolean {
    if (!(state.gestureZoom > ctx.minScale + 1e-9 && state.gestureZoom < ctx.maxScale - 1e-9)) {
      return false
    }
    val limits = MirrorFocalZoom.panLimits(ctx.view, ctx.content, ctx.baseScale, state.gestureZoom)
    return abs(state.offset.x) < limits.x - 1e-9 && abs(state.offset.y) < limits.y - 1e-9
  }

  private fun midpoint(first: Pt, second: Pt): Pt =
    Pt((first.x + second.x) / 2.0, (first.y + second.y) / 2.0)
}

/** One check per behavior the comparison establishes. */
class ScaleDetectorAssessmentTest {
  private fun outcome(name: String) =
    ScaleDetectorAssessment.run(ScaleDetectorAssessment.scenarios().first { it.name == name })

  @Test
  fun aPinchStartingBelowMinSpanLosesEvenMoreScaleInAosp() {
    val o = outcome("pinchFrom120")
    assertEquals(MirrorTwoFingerGesture.Mode.PINCH, o.oursMode)
    assertEquals(320.0 / 120.0, o.oursZoom, 1e-9)
    assertEquals(1, o.aospBegins)
    assertTrue(
      "aosp raw ${o.aospRawScale} must be well below ours ${o.oursZoom}",
      o.aospRawScale < o.oursZoom * 0.75,
    )
  }

  @Test
  fun aSymmetricPinchAboveMinSpanLosesAospSpanSlop() {
    val o = outcome("pinchFrom200")
    assertEquals(2.0, o.oursZoom, 1e-9)
    assertTrue("aosp raw ${o.aospRawScale} must be below ours ${o.oursZoom}", o.aospRawScale < o.oursZoom)
    assertTrue("aosp raw ${o.aospRawScale} must be near ours", o.aospRawScale > o.oursZoom * 0.85)
  }

  @Test
  fun aospFocusOnlyDriftsWhileOursAndFocusPanTrackTheFingers() {
    val o = outcome("pinchWhileTranslating")
    assertTrue("ours max drift ${o.oursMaxDrift}", o.oursMaxDrift < 1e-6)
    assertTrue("focus+pan max drift ${o.focusPanMaxDrift}", o.focusPanMaxDrift < 1e-6)
    assertTrue("focus-only max drift ${o.focusOnlyMaxDrift}", o.focusOnlyMaxDrift > 0.2)
    assertTrue("focus-only end drift ${o.focusOnlyEndDrift}", o.focusOnlyEndDrift > 5.0)
    assertTrue("ours end drift ${o.oursEndDrift}", o.oursEndDrift < 1e-6)
  }

  @Test
  fun aTwoFingerPanNeverBeginsAospScaleButOursScrolls() {
    val o = outcome("twoFingerPan")
    assertEquals(0, o.aospBegins)
    assertEquals(MirrorTwoFingerGesture.Mode.SCROLL, o.oursMode)
    assertEquals(1.0, o.oursZoom, 0.0)
  }

  @Test
  fun fingerJitterTurnsAPanIntoAospScale() {
    val o = outcome("twoFingerPanWithJitter")
    assertTrue("aosp begins ${o.aospBegins}", o.aospBegins > 0)
    assertEquals(MirrorTwoFingerGesture.Mode.SCROLL, o.oursMode)
    assertEquals(1.0, o.oursZoom, 0.0)
  }

  @Test
  fun aReLandingLosesAospScaleButNotOurs() {
    val o = outcome("staggeredReLand")
    assertEquals(MirrorTwoFingerGesture.Mode.PINCH, o.oursMode)
    assertEquals(1.5, o.oursZoom, 1e-9)
    assertTrue("aosp raw ${o.aospRawScale} vs ours ${o.oursZoom}", o.aospRawScale < o.oursZoom * 0.9)
  }

  @Test
  fun equalSpreadAndTravelScalesInAospButScrollsInOurs() {
    val o = outcome("equalSpreadAndTravel")
    assertTrue("aosp begins ${o.aospBegins}", o.aospBegins > 0)
    assertEquals(MirrorTwoFingerGesture.Mode.SCROLL, o.oursMode)
    assertEquals(1.0, o.oursZoom, 0.0)
  }
}
