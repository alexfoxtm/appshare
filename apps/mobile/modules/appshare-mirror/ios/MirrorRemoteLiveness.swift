import Foundation

/// The local bridge can stay connected after its Mac disappears. Mirror
/// hosts echo pings even while idle. Dedicated Terminal links forbid them.
struct MirrorRemoteLiveness {
  struct Timing: Equatable {
    /// One probe a second. The legacy Sill client used 0.25 s.
    var pingInterval: TimeInterval = 1
    /// Silence bound before any round trip has been measured.
    var floor: TimeInterval = 8
    /// The bound is this many worst recent round trips when that is larger.
    var rttFactor: TimeInterval = 4
    /// A round trip older than this stops widening the bound.
    var rttLifetime: TimeInterval = 30

    init(
      pingInterval: TimeInterval = 1, floor: TimeInterval = 8,
      rttFactor: TimeInterval = 4, rttLifetime: TimeInterval = 30
    ) {
      self.pingInterval = pingInterval
      self.floor = floor
      self.rttFactor = rttFactor
      self.rttLifetime = rttLifetime
    }
  }

  let timing: Timing
  private var lastInbound: TimeInterval
  private var samples: [(at: TimeInterval, rtt: TimeInterval)] = []
  private var pending: [(payload: Data, sentAt: TimeInterval)] = []
  private var nextPayload: UInt64 = 0

  init(now: TimeInterval, timing: Timing = Timing()) {
    self.timing = timing
    self.lastInbound = now
  }

  /// Any bytes read from the host prove it is still there, frames or not.
  mutating func received(at now: TimeInterval) {
    lastInbound = now
  }

  /// Starts one probe and returns its payload; the host echoes it in its pong.
  mutating func ping(at now: TimeInterval) -> Data {
    nextPayload &+= 1
    let payload = withUnsafeBytes(of: nextPayload.bigEndian) { Data($0) }
    pending.append((payload, now))
    if pending.count > 8 { pending.removeFirst(pending.count - 8) }
    return payload
  }

  /// One kind 11 frame. Only a payload this link sent measures a round trip,
  /// but any pong is inbound proof of the far end. Returns the measured round
  /// trip in seconds, or nil when this pong matched no probe of this link.
  @discardableResult
  mutating func pong(_ payload: Data, at now: TimeInterval) -> TimeInterval? {
    received(at: now)
    guard let index = pending.firstIndex(where: { $0.payload == payload }) else { return nil }
    let sent = pending[index].sentAt
    pending.removeSubrange(0...index)
    samples.removeAll { now - $0.at > timing.rttLifetime }
    samples.append((now, now - sent))
    return now - sent
  }

  func silenceLimit(at now: TimeInterval) -> TimeInterval {
    let worst = samples.reduce(0.0) { peak, sample in
      now - sample.at <= timing.rttLifetime ? max(peak, sample.rtt) : peak
    }
    return max(timing.floor, timing.rttFactor * worst)
  }

  func isLost(at now: TimeInterval) -> Bool {
    now - lastInbound > silenceLimit(at: now)
  }
}
