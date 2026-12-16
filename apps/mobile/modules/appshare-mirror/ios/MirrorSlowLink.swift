import Foundation

/// One boolean from the facts a live link already holds: is it slow?
///
/// Round trip only. A still desktop sends no frames but answers pings on time,
/// so the picture's age is never an input. The baseline is the median of the
/// round trips seen outside a slow stretch: a slow sample never enters it, so
/// the slow stretch cannot widen its own threshold and hide itself. A decoder
/// repairing its own loss is not the link's fault, and no live share means
/// nothing is judged at all.
///
/// The numbers are shared with MirrorSlowLink.kt; change one only with
/// evidence, on both platforms.
struct MirrorSlowLink {
  struct Timing: Equatable {
    /// No round trip under this is slow, however good the baseline.
    var floorMillis = 250
    /// Slow is also this multiple of the recent baseline.
    var baselineFactor = 3
    /// Stay over the threshold this long before calling it slow.
    var slowDwellMillis = 2_000
    /// Stay under it this long before clearing.
    var clearDwellMillis = 3_000
    /// Baseline samples kept: one probe a second covers 30 s.
    var baselineSamples = 30
  }

  let timing: Timing
  private var recent: [Int] = []
  private var slowSince: Int?
  private var fastSince: Int?
  private var slow = false

  init(timing: Timing = Timing()) {
    self.timing = timing
  }

  var isSlow: Bool { slow }

  /// Median of the recent non-slow round trips; 0 before any.
  func baselineMillis() -> Int {
    guard !recent.isEmpty else { return 0 }
    return recent.sorted()[recent.count / 2]
  }

  /// One ping round trip at `at` (monotonic ms). `recovering` is the decoder
  /// waiting for its own keyframe; `sharing` is a live share on screen.
  /// Returns the verdict. Call `reset` on a share end, reconnect or route
  /// change.
  mutating func sample(at: Int, rttMillis: Int, recovering: Bool, sharing: Bool) -> Bool {
    guard sharing else {
      reset()
      return false
    }
    if recovering {
      // The decoder is repairing its own loss: no verdict while it does, and
      // the dwell starts over after, so its recovery is never announced.
      slowSince = nil
      fastSince = nil
      slow = false
      return false
    }
    // The first round trip seeds the baseline even if it is high: a remote
    // route's ordinary round trip must not be judged against the floor forever.
    if recent.isEmpty { record(rttMillis) }
    let threshold = max(timing.floorMillis, timing.baselineFactor * baselineMillis())
    if rttMillis >= threshold {
      fastSince = nil
      slowSince = slowSince ?? at
      if at - (slowSince ?? at) >= timing.slowDwellMillis { slow = true }
    } else {
      slowSince = nil
      if slow {
        fastSince = fastSince ?? at
        if at - (fastSince ?? at) >= timing.clearDwellMillis { slow = false }
      } else {
        fastSince = nil
      }
      // Only a round trip outside the slow band is a baseline; the slow
      // stretch never widens the threshold it must cross.
      if !slow { record(rttMillis) }
    }
    return slow
  }

  /// A share end, reconnect or route change: the next sample starts fresh.
  mutating func reset() {
    recent.removeAll()
    slowSince = nil
    fastSince = nil
    slow = false
  }

  private mutating func record(_ rttMillis: Int) {
    recent.append(rttMillis)
    if recent.count > timing.baselineSamples { recent.removeFirst(recent.count - timing.baselineSamples) }
  }
}
