import Foundation
#if canImport(StreamProtocol)
import StreamProtocol
#endif

/// AppShare's native slider in App Windows on this device (kind 219, `ScopedSlider`): which tagged release a host's
/// `open` may answer, the one open adjustment, which `set` a release sends, and which `result` may still change it.
///
/// A left release on a shared app window goes out tagged (`ScopedFieldTap`) while the list offers `fieldTapScope`. When
/// it landed on a writable Mac slider, the host answers `open` with that release's token instead of a click. Only the
/// latest tagged release on the same share scope and input route (connection, session, window and switch scope) can
/// open one. The adjustment previews a drag here (`Drag`) and sends one `set` per lift that moved the thumb, and only
/// when the value differs from what the Mac holds or was last asked for; a cancelled touch sends nothing, and the
/// control goes back to the adjustment's latest value, whatever answered while the finger was down. A set the link
/// would not take (the connection is held for a move) is never left waiting: the adjustment stays where it was, says
/// so, and the same value can be released again. Only the latest set's `result` applies: it carries what the Mac read
/// back, which can differ from the request when the slider snaps. A refusal, or a write without a readback, retires
/// the adjustment: nothing is retried, and that receipt replaces an earlier "couldn't send" note. Without a readback
/// the Mac's value is unknown and nothing is shown as its value.
/// A new tagged release, a changed scope or route, the person's dismissal, the scene leaving the front or a new
/// connection ends it: nothing more is sent or applied.
///
/// Pure, main thread in StreamClient; checked in Tests/checks/scoped-slider-client.
struct ScopedSliderModel: Equatable {
    struct Tap: Equatable {
        let token: String
        let scope: String
        let route: String
    }

    struct Pending: Equatable {
        let edit: String
        let value: Double
    }

    struct Adjustment: Equatable, Identifiable {
        let scope: String
        let target: String
        let route: String
        let minimum: Double
        let maximum: Double
        /// The only values the slider accepts, strictly increasing; nil: continuous.
        let allowed: [Double]?
        let label: String?
        /// What the Mac holds: the open's value, then each answered set's readback. After a write whose readback was
        /// missing it is the value asked for, and after a refusal without one the last value known; both unconfirmed
        /// (`confirmed` false), never shown as the Mac's.
        var macValue: Double
        /// False once a result came back without a readback: what the Mac holds is unknown.
        var confirmed = true
        /// The host retired the target (a refusal, or a write it could not read back): nothing more is sent, and a
        /// new tap on the slider in the picture opens a fresh adjustment.
        var retired = false
        /// The set awaiting its result.
        var pending: Pending?
        /// The person's latest release never left this device: the link would not take its set, so nothing awaits a
        /// result for it and the same value can be released again.
        var undelivered = false
        /// The latest answered set's status.
        var status: ScopedSlider.Status?

        var id: String { target }

        /// What the card shows when nothing is being dragged: the value asked for while its set is unanswered,
        /// otherwise what the Mac holds.
        var shown: Double { pending?.value ?? macValue }

        /// `value` inside the bounds, and on the nearest allowed value when the slider has them (an advertised value
        /// itself is always kept exactly).
        func snapped(_ value: Double) -> Double {
            guard value.isFinite else { return macValue }
            let inside = min(max(value, minimum), maximum)
            guard let allowed, !allowed.isEmpty else { return inside }
            if allowed.contains(inside) { return inside }
            return allowed.min { abs($0 - inside) < abs($1 - inside) } ?? inside
        }

        /// The native control's range: one evenly spaced position per allowed value, so uneven ticks are each as easy
        /// to reach, or the bounds of a continuous slider.
        var positions: ClosedRange<Double> {
            if let allowed, allowed.count > 1 { return 0...Double(allowed.count - 1) }
            return minimum...maximum
        }

        /// Where `value` sits on the native control.
        func position(of value: Double) -> Double {
            guard let allowed, allowed.count > 1 else { return min(max(value, minimum), maximum) }
            let tick = snapped(value)
            return Double(allowed.firstIndex(of: tick) ?? 0)
        }

        /// The value at a position of the native control: an allowed value exactly, or a continuous one on the drag's
        /// step (`dragDigits`) inside the bounds.
        func value(at position: Double) -> Double {
            guard position.isFinite else { return macValue }
            if let allowed, allowed.count > 1 {
                return allowed[Int(min(max(position.rounded(), 0), Double(allowed.count - 1)))]
            }
            let scale = pow(10, Double(dragDigits))
            return min(max((position * scale).rounded() / scale, minimum), maximum)
        }

        /// Fraction digits a continuous drag moves in: about a thousand steps across the range.
        var dragDigits: Int {
            guard allowed == nil else { return 0 }
            return min(max(Int((3 - log10(maximum - minimum)).rounded(.up)), 0), Self.maximumDigits)
        }

        /// One adjustment step from `value` (VoiceOver's increment and decrement): the next allowed value, or a
        /// twentieth of the range on a continuous slider.
        func stepped(from value: Double, up: Bool) -> Double {
            if let allowed, allowed.count > 1 {
                let index = Int(position(of: value))
                return allowed[min(max(index + (up ? 1 : -1), 0), allowed.count - 1)]
            }
            return self.value(at: value + (up ? 1 : -1) * (maximum - minimum) / 20)
        }

        /// The line under the slider: a release that never left, a set awaiting its result, or why the slider went
        /// inactive. Only a value the Mac read back is named as the one it kept.
        var note: String? {
            if undelivered { return "Couldn't send that to the Mac. Try again." }
            if pending != nil { return "Setting on the Mac…" }
            if status == .refused {
                return confirmed ? "The Mac kept \(readout(macValue))." : "The Mac didn't take the change."
            }
            if !confirmed { return "The Mac didn't confirm the value." }
            return nil
        }

        /// The value as the person reads it, and VoiceOver speaks it: as many fraction digits as the value has (the
        /// Mac's 25.4 stays 25.4, 0.002 stays 0.002), up to what tells every allowed value apart, a continuous drag's
        /// step, or six places, whichever is most.
        func readout(_ value: Double) -> String {
            let most = max(6, allowed?.map(Self.exactDigits).max() ?? dragDigits)
            let digits = min(Self.exactDigits(value), most)
            return value.formatted(.number.precision(.fractionLength(0...digits)).grouping(.never))
        }

        static let maximumDigits = 12

        /// The fewest fraction digits that write `value` exactly, at most `maximumDigits`.
        static func exactDigits(_ value: Double) -> Int {
            (0...maximumDigits).first { places in
                let scale = pow(10, Double(places))
                return (value * scale).rounded() / scale == value
            } ?? maximumDigits
        }
    }

    /// One touch on the native control, from touch-down to lift or cancellation: what the card previews, and the one
    /// value a lift sends. A lift where the thumb ends where it started sends nothing, nor does a cancellation.
    struct Drag: Equatable {
        /// The control's position and the value shown at touch-down.
        let startPosition: Double
        let startValue: Double
        /// The value previewed now.
        private(set) var value: Double

        init(position: Double, value: Double) {
            startPosition = position
            startValue = value
            self.value = value
        }

        /// The thumb moved to `position`; back on its starting position it shows the starting value again.
        mutating func moved(to position: Double, on adjustment: Adjustment) {
            value = position == startPosition ? startValue : adjustment.value(at: position)
        }

        /// The touch lifted: the value to send, nil when it is the one shown at touch-down.
        var released: Double? { value == startValue ? nil : value }

        /// The touch ended, lifted or cancelled (`lifted` false). A lift somewhere new hands its value to `send`, which
        /// is true when it went out; the control then shows that value. Otherwise it shows the adjustment's latest
        /// (`shown`), which a result may have changed while the finger was down, not the value from touch-down.
        func ended(lifted: Bool, on adjustment: Adjustment, send: (Double) -> Bool) -> Double {
            if lifted, let value = released, send(value) { return value }
            return adjustment.shown
        }
    }

    private(set) var tap: Tap?
    private(set) var adjustment: Adjustment?

    /// The share scope this device tags its App Windows left releases with: the list's `fieldTapScope` while it offers
    /// tagged releases to this paired device on a shared window. Nil: releases go untagged, as before.
    static func tapScope(in list: WindowList, paired: Bool) -> String? {
        guard paired, list.scopedWindow == true, list.scopedFieldTap == ScopedFieldTap.generation,
              case .window = list.active, let scope = list.fieldTapScope,
              ScopedFieldEdit.isValidToken(scope) else { return nil }
        return scope
    }

    /// The list makes kind 219 live for that scope.
    static func offersSlider(in list: WindowList, paired: Bool) -> Bool {
        tapScope(in: list, paired: paired) != nil && list.scopedSlider == ScopedSlider.generation
    }

    /// A tagged release went out on `route`: the only one an `open` may answer now. An open adjustment ends, as the
    /// person moved on to another control.
    mutating func tapped(token: String, scope: String, route: String) {
        tap = Tap(token: token, scope: scope, route: route)
        adjustment = nil
    }

    /// The host's `open`: admitted only as the answer to the latest tagged release, on the scope the list still makes
    /// live and the route that release took. True when it opened the adjustment.
    mutating func open(_ message: ScopedSlider, liveScope: String?, route: String?) -> Bool {
        guard message.op == .open, message.isValid, let tap, let liveScope, let route,
              message.scope == liveScope, tap.scope == liveScope, tap.route == route, message.tap == tap.token,
              let value = message.value, let minimum = message.minimum, let maximum = message.maximum else { return false }
        self.tap = nil
        adjustment = Adjustment(scope: message.scope, target: message.target, route: route, minimum: minimum,
                                maximum: maximum, allowed: message.allowed, label: message.label, macValue: value)
        return true
    }

    /// The person released the control at `value`: the `set` under the fresh token `edit`, handed to `send`, which
    /// is true when the link took it. Returns the set when it went out; it then awaits its result. Nil when nothing
    /// went: no live adjustment on this scope and route, the value is what the Mac holds or was already asked for, or
    /// the link would not take it, which changes nothing but `undelivered`.
    mutating func set(_ value: Double, liveScope: String?, route: String?, edit: String,
                      send: (ScopedSlider) -> Bool) -> ScopedSlider? {
        guard var adjustment, !adjustment.retired, adjustment.scope == liveScope, adjustment.route == route,
              ScopedFieldEdit.isValidToken(edit) else { return nil }
        let requested = adjustment.snapped(value)
        // A set in flight already asks for this value; otherwise the Mac holds it, when that is known.
        let unneeded = adjustment.pending.map { requested == $0.value }
            ?? (adjustment.confirmed && requested == adjustment.macValue)
        let set = ScopedSlider.set(scope: adjustment.scope, target: adjustment.target, edit: edit, value: requested)
        guard !unneeded, send(set) else {
            // The latest release asked for nothing new, or never left: only the note can change.
            adjustment.undelivered = !unneeded
            self.adjustment = adjustment
            return nil
        }
        adjustment.pending = Pending(edit: edit, value: requested)
        adjustment.status = nil
        adjustment.undelivered = false
        self.adjustment = adjustment
        return set
    }

    /// The host's `result`: applied only to the open adjustment's latest set. True when it changed the adjustment.
    mutating func result(_ message: ScopedSlider) -> Bool {
        guard message.op == .result, message.isValid, var adjustment, message.scope == adjustment.scope,
              message.target == adjustment.target, let pending = adjustment.pending, message.edit == pending.edit,
              let status = message.status else { return false }
        switch (status, message.value) {
        case (_, let value?):
            adjustment.macValue = min(max(value, adjustment.minimum), adjustment.maximum)
        case (.unchanged, nil):
            adjustment.macValue = pending.value   // the request equalled what the Mac holds
        case (.set, nil):
            // Written, but the Mac's value could not be read back, and the host retired the target.
            adjustment.macValue = pending.value
            adjustment.confirmed = false
        case (.refused, nil):
            // Nothing was written, but the Mac did not say what it holds, which may have changed there.
            adjustment.confirmed = false
        }
        if status == .refused || !adjustment.confirmed {
            adjustment.retired = true
            // The Mac's last word replaces an earlier local rejection. A live adjustment can still be retried.
            adjustment.undelivered = false
        }
        adjustment.pending = nil
        adjustment.status = status
        self.adjustment = adjustment
        return true
    }

    /// A list or route change: keeps only what still matches the live scope and route.
    mutating func keep(liveScope: String?, route: String?) {
        if let tap, tap.scope != liveScope || tap.route != route { self.tap = nil }
        if let adjustment, adjustment.scope != liveScope || adjustment.route != route { self.adjustment = nil }
    }

    /// Dismissed, or the connection or scene went: nothing more is sent or applied.
    mutating func end() {
        tap = nil
        adjustment = nil
    }
}
