import Foundation

/// The per-viewer Auto streaming policy for a remote Mirror: how big and how fast its picture is
/// allowed to be, and how the one-second congestion samples move it.
///
/// A Tailscale viewer that opens Auto used to start at the display's own size (5120×2880 here) and
/// its full rate, which lags. Auto now starts small and cheap, 1280 on the long edge at 30 fps,
/// grows a step only after sustained good delivery, and drops promptly when pressure persists.
/// Its two dimensions are independent, and each is Auto only when the viewer left it Auto:
/// an absent long edge is Auto, and `autoFPS` true is Auto. An explicit choice is never moved by
/// pressure, and a legacy viewer (`autoFPS` nil) keeps the rate it asked for.
///
/// Each server reading represents one second. Idle breaks both good streaks and leaves the
/// post-pressure settle window untouched; it neither adds pressure nor clears it. Only healthy
/// seconds count toward recovery and clear the fall's clock.
enum AutoStreamPolicy {
    /// The long edge Auto opens at: about 1280×720 on a 16:9 display.
    static let initialLongEdge = 1280
    /// The long edge Auto may grow to after sustained good delivery.
    static let raisedLongEdge = 1920
    /// The rate Auto opens at, and the step between its ladder's rounds.
    static let startFPS = 30
    /// The rate Auto grows to while delivery is healthy.
    static let healthyFPS = 60
    /// The rate Auto falls to under persistent pressure.
    static let pressuredFPS = 24
    /// The floor every rate is held to, as the host's own rules hold it.
    static let floorFPS = 24

    /// Consecutive good seconds before the rate may step up.
    static let raiseFPSAfter = 8
    /// Consecutive good seconds before the long edge may grow.
    static let raiseLongEdgeAfter = 20
    /// Consecutive congested seconds before Auto falls.
    static let fallAfter = 3
    /// Good seconds after a fall in which nothing is raised, whatever the samples say.
    static let settleAfterFall = 20

    /// What one viewer's stream currently asks of its encoder. `autoLongEdge` and `autoFPS` say
    /// which fields Auto owns; the other field is the viewer's explicit choice and stays put.
    struct Caps: Equatable {
        var longEdge: Int?
        var fps: Int
        var autoLongEdge: Bool
        var autoFPS: Bool
    }

    /// One viewer's Auto state across its requests and pressure samples.
    struct State: Equatable {
        private(set) var caps = Caps(longEdge: nil, fps: healthyFPS, autoLongEdge: false, autoFPS: false)
        /// The viewer's own rate, the ceiling Auto never passes.
        private var requestedFPS = healthyFPS
        /// The viewer's explicit long edge while Auto does not own it.
        private var explicitLongEdge: Int?
        private var remote = false
        private var longEdgeLevel = initialLongEdge
        private var fpsLevel = startFPS
        private var goodFPS = 0
        private var goodLongEdge = 0
        private var pressured = 0
        private var settled = 0

        /// Whether either dimension is Auto: only then does a pressure sample mean anything.
        var auto: Bool { caps.autoLongEdge || caps.autoFPS }

        init() {}

        /// A viewer's request: its Mirror start or a viewport. An explicit value replaces what was
        /// there; an Auto dimension keeps the level it reached and starts its dwell over. It is no
        /// evidence of health, so pressure already counted still counts: a viewer changing
        /// viewports every second cannot postpone the fall.
        mutating func request(longEdge: Int?, fps: Int, autoFPS: Bool?, remote: Bool) {
            self.remote = remote
            requestedFPS = max(floorFPS, fps)
            explicitLongEdge = longEdge
            let wasAutoLongEdge = caps.autoLongEdge
            let wasAutoFPS = caps.autoFPS
            caps.autoLongEdge = longEdge == nil
            caps.autoFPS = autoFPS == true
            if caps.autoLongEdge, !wasAutoLongEdge { longEdgeLevel = initialLongEdge }
            if caps.autoFPS, !wasAutoFPS { fpsLevel = startFPS }
            resetDwell()
            if !auto { settled = 0 }
            publish()
        }

        /// The good streaks only: idle and a request are not evidence of health, and only a
        /// healthy second clears pressure (the fall's clock keeps running through them).
        private mutating func resetDwell() {
            goodFPS = 0
            goodLongEdge = 0
        }

        /// One second's sample. Returns whether the published caps changed, so the caller only
        /// touches its encoder when it must; the counters move even when they do not.
        @discardableResult
        mutating func sample(_ reading: MirrorPressure.Reading) -> Bool {
            guard remote, auto else { return false }
            let before = caps
            switch reading {
            case .idle:
                resetDwell()
                return false
            case .pressured:
                goodFPS = 0
                goodLongEdge = 0
                pressured += 1
                // Pressure renews the quiet window even when Auto is already at its floor: the
                // next raise waits for a full run of good seconds after the last bad one.
                settled = max(settled, settleAfterFall)
                if pressured >= fallAfter {
                    pressured = 0
                    if caps.autoFPS { fpsLevel = pressuredFPS }
                    if caps.autoLongEdge { longEdgeLevel = initialLongEdge }
                }
            case .healthy:
                pressured = 0
                if settled > 0 {
                    settled -= 1
                } else {
                    goodFPS += 1
                    goodLongEdge += 1
                    if caps.autoFPS, fpsLevel < healthyTarget, goodFPS >= raiseFPSAfter {
                        fpsLevel = fpsLevel < startFPS ? startFPS : healthyFPS
                        goodFPS = 0
                    }
                    if caps.autoLongEdge, longEdgeLevel < raisedLongEdge, goodLongEdge >= raiseLongEdgeAfter {
                        longEdgeLevel = raisedLongEdge
                        goodLongEdge = 0
                    }
                }
            }
            publish()
            return caps != before
        }

        /// Healthy delivery never asks for more than the viewer's own rate.
        private var healthyTarget: Int { min(healthyFPS, requestedFPS) }

        private mutating func publish() {
            caps.longEdge = caps.autoLongEdge
                ? (remote ? longEdgeLevel : nil)
                : explicitLongEdge
            caps.fps = caps.autoFPS
                ? (remote ? min(fpsLevel, requestedFPS) : requestedFPS)
                : requestedFPS
        }
    }
}
