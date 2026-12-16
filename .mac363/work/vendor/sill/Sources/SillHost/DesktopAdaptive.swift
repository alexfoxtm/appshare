import Foundation

/// The plain Desktop's adaptive test setting as pure policy: the opt-in toggle, the connected
/// clients' negotiated rates, and what a change asks of the running capture gate. The gate itself
/// is AdaptiveFrameGate; this decides when it is made, replaced or re-ceilinged, so the toggle and
/// the viewport/departure transitions are fixtures (Tests/checks/desktop-adaptive) rather than
/// ScreenCaptureKit runs.
enum DesktopAdaptive {
    /// A client's wanted rate, as the stream takes it: 24 to 120, 60 when it did not say (an older
    /// client). The same clamp `wantedFPS` applies, so the gate is never paced below what the
    /// stream can run.
    static func rate(_ fps: Int?) -> Int { min(120, max(24, fps ?? 60)) }

    /// The gate's ceiling: the slowest connected client's rate, so no viewer is paced faster than
    /// its panel. Nil when no client said: the capture's own rate is then the ceiling.
    static func viewerFPS<S: Sequence>(_ rates: S) -> Int? where S.Element == Int {
        rates.map(rate).min()
    }

    /// One change to the running gate, in order.
    enum Step: Equatable {
        /// Hand over the newest pending picture before the gate is replaced: turning the gate off
        /// must not drop the last picture.
        case flushPending
        /// Replace the gate. Off leaves frames unpaced; a fresh gate starts at the ceiling.
        case reset(enabled: Bool, ceiling: Int, fullCadence: Bool)
        /// Keep the gate and its pending picture, and move its ceiling.
        case ceiling(Int)
        /// Keep the gate and change the temporary full-cadence policy.
        case fullCadence(Bool)
    }

    /// What the capture should run: the opt-in toggle and the viewer ceiling.
    struct Plan: Equatable {
        var enabled: Bool
        var viewerFPS: Int?
    }

    /// A committed start's re-application: the current plan, and the epoch it is addressed to.
    struct Reapply: Equatable {
        var scope: UUID
        var plan: Plan
    }

    /// The CURRENT setting re-applied after a start commits, or nil when there is nothing: only a
    /// real picture (the black placeholder has no gate), and only an epoch that is still the live
    /// one (a superseded start's capture is gone). Addressed to that exact epoch, never the
    /// nil-scope wildcard, which would reach another capture. A toggle re-ceilings the gate it
    /// made; it never restarts capture.
    static func reapply(scope: UUID?, live: UUID, placeholder: Bool,
                        enabled: Bool, viewerFPS: Int?) -> Reapply? {
        guard !placeholder, let scope, scope == live else { return nil }
        return Reapply(scope: scope, plan: Plan(enabled: enabled, viewerFPS: viewerFPS))
    }

    /// What the menu publishes for a running stream: the plan actually applied to the gate (the
    /// post-await re-application), else the setting the start was made with. A stale snapshot
    /// never wins over a live re-application, so the menu cannot show a rate the gate no longer has.
    static func published(started: Plan?, applied: Plan?) -> Plan? { applied ?? started }

    /// The plan a start attaches, or nil when this stream cannot have a gate: only a real capture
    /// (not the `--synthetic` test pattern) with a real filter. The menu then reports no adaptive
    /// stream, whatever the toggle says.
    static func started(enabled: Bool, viewerFPS: Int?, synthetic: Bool, hasFilter: Bool) -> Plan? {
        guard !synthetic, hasFilter else { return nil }
        return Plan(enabled: enabled, viewerFPS: viewerFPS)
    }

    /// What `WindowCapture.configureAdaptive` does to a running capture. A toggle replaces the gate,
    /// flushing the pending picture first when it goes off; a viewport, a departure or a reset only
    /// moves the ceiling, so the pending picture keeps its trailing wake (and its hard hold cap).
    static func steps(enabled: Bool, wasEnabled: Bool, ceiling: Int, wasCeiling: Int,
                      fullCadence: Bool, wasFullCadence: Bool) -> [Step] {
        guard enabled == wasEnabled else {
            return (wasEnabled ? [.flushPending] : [])
                + [.reset(enabled: enabled, ceiling: ceiling, fullCadence: fullCadence)]
        }
        var steps: [Step] = []
        if ceiling != wasCeiling { steps.append(.ceiling(ceiling)) }
        if fullCadence != wasFullCadence { steps.append(.fullCadence(fullCadence)) }
        return steps
    }
}
