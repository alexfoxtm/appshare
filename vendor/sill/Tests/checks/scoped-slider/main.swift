import CoreGraphics
import Foundation

// Drives ScopedSliderSession, the host's side of kind 219, with a fake Mac slider: what an open reports, which
// sets write once, and what each result says. Also the wire shape of ScopedSlider.

var failures = 0
func check(_ condition: Bool, _ label: String) {
    if condition { print("ok \(label)") } else { failures += 1; print("FAIL \(label)") }
}

/// One slider on the fake Mac. `snap` is what the Mac does with a written value (stepped, or an app that coerces).
final class FakeSlider {
    var value: Double, minimum: Double, maximum: Double, allowed: [Double]?
    var enabled = true, inWindow = true, readable = true
    var label: String?
    /// Its `AXIdentifier`; an app can reuse the element for another control and rename it.
    var identifier: String?
    var snap: ((Double) -> Double)?
    /// Runs during the next value read (the app changes the control meanwhile).
    var onRead: (() -> Void)?
    /// Runs during each identifier read, with its count since `identityReads` was last reset; and after a write.
    var identityReads = 0
    var onIdentity: ((Int) -> Void)?
    var afterWrite: (() -> Void)?
    /// Accessibility refuses the write (`invalidUIElement`), or the value cannot be read back after it.
    var writeFails = false, unreadableAfterWrite = false
    var writes: [Double] = []
    var attempts = 0
    /// The slider's track on screen; any point on it hits the slider, whatever its value.
    let track: ClosedRange<Double>
    init(value: Double, minimum: Double = 0, maximum: Double = 100, allowed: [Double]? = nil, track: ClosedRange<Double>) {
        self.value = value; self.minimum = minimum; self.maximum = maximum; self.allowed = allowed; self.track = track
    }
}

final class FakeMac {
    var sliders: [Int: FakeSlider] = [:]
    var io: ScopedSliderIO<Int> {
        ScopedSliderIO(
            slider: { point in
                self.sliders.first { $0.value.track.contains(Double(point.x)) && point.y == 40
                    && $0.value.enabled && $0.value.inWindow }?.key
            },
            stillAdjustable: { self.sliders[$0].map { $0.enabled && $0.inWindow } ?? false },
            identity: { element in
                guard let slider = self.sliders[element] else { return nil }
                slider.identityReads += 1
                slider.onIdentity?(slider.identityReads)
                return slider.identifier.map(ScopedSliderIdentity.named) ?? .unnamed
            },
            read: { element in
                if let hook = self.sliders[element]?.onRead { self.sliders[element]?.onRead = nil; hook() }
                return self.sliders[element].flatMap { $0.readable ? $0 : nil }.flatMap {
                    ScopedSliderReading.read(value: NSNumber(value: $0.value), minimum: NSNumber(value: $0.minimum),
                                             maximum: NSNumber(value: $0.maximum),
                                             allowed: $0.allowed.map { $0.map { NSNumber(value: $0) } })
                }
            },
            label: { self.sliders[$0]?.label },
            write: { element, value in
                guard let slider = self.sliders[element] else { return false }
                slider.attempts += 1
                guard !slider.writeFails else { return false }
                slider.writes.append(value)
                slider.value = slider.snap?(value) ?? value
                if slider.unreadableAfterWrite { slider.readable = false }
                slider.afterWrite?()
                return true
            })
    }
}

func token() -> String { UUID().uuidString.lowercased() }
let scope = token()
let always: () -> Bool = { true }
func roundTrips(_ message: ScopedSlider) -> Bool { ScopedSlider.decode(message.encoded) == message }

@main struct Check {
    @MainActor static func main() {
        // Main path: a continuous slider, then a stepped one, then a Mac that coerces the value.
        let mac = FakeMac()
        let volume = FakeSlider(value: 50, track: 30...175)
        volume.label = "  Volume\n"
        volume.identifier = "volume"
        mac.sliders[1] = volume
        let session = ScopedSliderSession(io: mac.io)
        let tap = token()
        let left = session.open(at: CGPoint(x: 35, y: 40), tap: tap, scope: scope, allowsAction: always)
        let right = session.open(at: CGPoint(x: 170, y: 40), tap: tap, scope: scope, allowsAction: always)
        check(left?.op == .open && left?.value == 50 && right?.value == 50 && left?.minimum == 0 && left?.maximum == 100
              && left?.allowed == nil && left?.tap == tap && left?.scope == scope && left?.label == "Volume"
              && volume.writes.isEmpty,
              "an open reports the Mac's value, bounds and label, the same at either end of the track, and writes nothing")
        check(left.map(roundTrips) == true && left?.target != right?.target && session.targetToken == right?.target,
              "an open round-trips the wire, and each open names a fresh target that replaces the last")
        let target = right!.target
        let edit = token()
        let first = session.set(.set(scope: scope, target: target, edit: edit, value: 81), scope: scope, allowsAction: always)
        let second = session.set(.set(scope: scope, target: target, edit: token(), value: 23), scope: scope, allowsAction: always)
        let same = session.set(.set(scope: scope, target: target, edit: token(), value: 23), scope: scope, allowsAction: always)
        check(first == .result(scope: scope, target: target, edit: edit, status: .set, value: 81) && second?.value == 23
              && second?.status == .set && same?.status == .unchanged && same?.value == 23 && volume.writes == [81, 23]
              && first.map(roundTrips) == true,
              "each set writes once and answers the Mac's value; sequential edits each write; the same value writes nothing")

        let ticks = FakeSlider(value: 50, allowed: [0, 25, 50, 75, 100], track: 200...345)
        ticks.snap = { v in [0, 25, 50, 75, 100].min { abs($0 - v) < abs($1 - v) }! }
        mac.sliders[2] = ticks
        let stepped = session.open(at: CGPoint(x: 210, y: 40), tap: token(), scope: scope, allowsAction: always)
        let snapped = session.set(.set(scope: scope, target: stepped!.target, edit: token(), value: 75), scope: scope,
                                  allowsAction: always)
        let uneven = FakeSlider(value: 1, minimum: 0, maximum: 10, allowed: [0, 1, 2, 5, 10], track: 400...545)
        mac.sliders[3] = uneven
        let unevenOpen = session.open(at: CGPoint(x: 500, y: 40), tap: token(), scope: scope, allowsAction: always)
        let unevenSet = session.set(.set(scope: scope, target: unevenOpen!.target, edit: token(), value: 5), scope: scope,
                                    allowsAction: always)
        let coerce = FakeSlider(value: 50, track: 600...745)
        coerce.snap = { ($0 / 10).rounded() * 10 }
        mac.sliders[4] = coerce
        let coerced = session.open(at: CGPoint(x: 700, y: 40), tap: token(), scope: scope, allowsAction: always)
        let readback = session.set(.set(scope: scope, target: coerced!.target, edit: token(), value: 81), scope: scope,
                                   allowsAction: always)
        let close = session.set(.set(scope: scope, target: coerced!.target, edit: token(), value: 80.00000001),
                                scope: scope, allowsAction: always)
        // Listed values are matched exactly, even next to each other near zero on a large range, and arrive exactly
        // as Galaxy writes them (Kotlin's `1.0E-8`).
        let fine = FakeSlider(value: 0, allowed: [0, 0.00000001, 100], track: 1000...1145)
        mac.sliders[6] = fine
        let fineOpen = session.open(at: CGPoint(x: 1100, y: 40), tap: token(), scope: scope, allowsAction: always)!
        let tiny = session.set(ScopedSlider.decode(Data("""
            {"op":"set","scope":"\(scope)","target":"\(fineOpen.target)","edit":"\(token())","value":1.0E-8}
            """.utf8))!, scope: scope, allowsAction: always)
        let zero = session.set(.set(scope: scope, target: fineOpen.target, edit: token(), value: 0), scope: scope,
                               allowsAction: always)
        check(close?.status == .unchanged && coerce.writes == [81] && tiny?.status == .set && tiny?.value == 0.00000001
              && zero?.status == .set && zero?.value == 0 && fine.writes == [0.00000001, 0],
              "a continuous slider keeps its tolerance; adjacent listed values near zero stay distinct both ways")
        check(stepped?.allowed == [0, 25, 50, 75, 100] && snapped?.status == .set && snapped?.value == 75
              && ticks.writes == [75] && unevenOpen?.allowed == [0, 1, 2, 5, 10] && unevenSet?.value == 5
              && uneven.writes == [5] && readback?.status == .set && readback?.value == 80 && coerce.writes == [81],
              "stepped and unevenly spaced sliders list their values and write one of them; a coerced value comes back as read")

        // Failure regression: nothing is written for a stale, changed, refused or foreign request, or for a control that
        // stopped being the one offered by the time of the write; a failed or unreadable write is never reported as
        // the Mac's value and retires the target; an edit is answered and written once.
        let fresh = FakeSlider(value: 40, track: 800...945)
        fresh.identifier = "mix-a"
        mac.sliders[5] = fresh
        func reopen() -> ScopedSlider { session.open(at: CGPoint(x: 850, y: 40), tap: token(), scope: scope, allowsAction: always)! }
        func ask(_ open: ScopedSlider, _ value: Double, edit: String = token(),
                 allowsAction: () -> Bool = always) -> ScopedSlider? {
            session.set(.set(scope: scope, target: open.target, edit: edit, value: value), scope: scope,
                        allowsAction: allowsAction)
        }
        let old = reopen()
        var current = reopen()
        let staleEdit = token()
        let stale = ask(old, 60, edit: staleEdit)
        let outside = ask(current, 150)
        var calls = 0
        let lateRefusal = ask(current, 60, allowsAction: { calls += 1; return calls < 2 })
        current = reopen()
        let refused = ask(current, 60, allowsAction: { false })
        current = reopen()
        let foreign = session.set(.set(scope: token(), target: current.target, edit: token(), value: 60), scope: scope,
                                  allowsAction: always)
        fresh.maximum = 200
        let rescaled = ask(current, 60)
        fresh.maximum = 100
        current = reopen()
        fresh.enabled = false
        let disabled = ask(current, 60)
        fresh.enabled = true
        current = reopen()
        fresh.identifier = "mix-b"
        let renamed = ask(current, 71)
        fresh.identifier = "mix-a"
        current = reopen()
        fresh.onRead = { fresh.inWindow = false }
        let movedDuringRead = ask(current, 72)
        fresh.inWindow = true
        // The last identifier read before the write: identity before and after the value read (1, 2), then right
        // before the setter (3), where the window proof must come after it.
        current = reopen()
        fresh.identityReads = 0
        fresh.onIdentity = { if $0 == 3 { fresh.inWindow = false } }
        let movedDuringLastIdentity = ask(current, 72)
        fresh.onIdentity = nil
        fresh.inWindow = true
        // The last grant check (2, after the one before the set's own read) looks up the window's live bounds; the
        // app moves the slider into another window meanwhile, and the window keeps its bounds.
        current = reopen()
        var grants = 0
        let movedDuringGrant = ask(current, 72, allowsAction: {
            grants += 1
            if grants == 2 { fresh.inWindow = false }
            return true
        })
        fresh.inWindow = true
        current = reopen()
        session.forget()
        let paused = ask(current, 60)
        let offTick = session.open(at: CGPoint(x: 300, y: 40), tap: token(), scope: scope, allowsAction: always)!
        let between = session.set(.set(scope: scope, target: offTick.target, edit: token(), value: 30), scope: scope,
                                  allowsAction: always)
        check(stale == .result(scope: scope, target: old.target, edit: staleEdit, status: .refused, value: nil)
              && outside?.status == .refused && lateRefusal?.status == .refused && refused?.status == .refused
              && foreign == nil && rescaled?.status == .refused && disabled?.status == .refused
              && renamed?.status == .refused && movedDuringRead?.status == .refused && paused?.status == .refused
              && movedDuringLastIdentity?.status == .refused && movedDuringGrant?.status == .refused && grants == 2
              && between?.status == .refused && between?.value == 75 && fresh.writes.isEmpty && fresh.attempts == 0
              && ticks.writes == [75],
              "a replaced target, an out-of-range or off-tick value, a changed scale, a disabled slider, a renamed "
                  + "control, one moved out of the window during the value read, the last identifier read or the last "
                  + "grant check's bounds lookup, a retired "
                  + "target, a refusal before the write "
                  + "and another scope write nothing")
        let failedOpen = reopen()
        fresh.writeFails = true
        let failedEdit = token()
        let failed = ask(failedOpen, 60, edit: failedEdit)
        fresh.writeFails = false
        let afterFailure = ask(failedOpen, 61)
        let unreadOpen = reopen()
        fresh.unreadableAfterWrite = true
        let unreadEdit = token()
        let unread = ask(unreadOpen, 62, edit: unreadEdit)
        fresh.readable = true
        fresh.unreadableAfterWrite = false
        let notAgain = ask(unreadOpen, 63)
        let reusedOpen = reopen()
        fresh.afterWrite = { fresh.afterWrite = nil; fresh.onRead = { fresh.identifier = "mix-b"; fresh.value = 31 } }
        let reusedEdit = token()
        let reused = ask(reusedOpen, 72, edit: reusedEdit)
        let afterReuse = ask(reusedOpen, 73)
        fresh.identifier = "mix-a"
        current = reopen()
        fresh.snap = { min($0, 65) }
        let once = token()
        let clamped = ask(current, 93, edit: once)
        let between2 = ask(current, 50)
        let repeated = ask(current, 93, edit: once)
        let failedAgain = ask(current, 61, edit: failedEdit)
        check(failed == .result(scope: scope, target: failedOpen.target, edit: failedEdit, status: .refused, value: nil)
              && afterFailure?.status == .refused
              && unread == .result(scope: scope, target: unreadOpen.target, edit: unreadEdit, status: .set, value: nil)
              && notAgain?.status == .refused && clamped?.value == 65 && between2?.value == 50 && repeated == nil
              && reused == .result(scope: scope, target: reusedOpen.target, edit: reusedEdit, status: .set, value: nil)
              && afterReuse?.status == .refused
              && failedAgain == nil && fresh.writes == [62, 72, 93, 50] && fresh.attempts == 5,
              "a write Accessibility refuses is refused; one it cannot read back, or whose element became another "
                  + "control during the readback, is set without a value; each retires the target; a repeated edit, even "
                  + "after others, is not answered or written again")
        let elsewhere = session.open(at: CGPoint(x: 10, y: 40), tap: token(), scope: scope, allowsAction: always)
        fresh.enabled = false
        let onDisabled = session.open(at: CGPoint(x: 850, y: 40), tap: token(), scope: scope, allowsAction: always)
        let notAllowed = session.open(at: CGPoint(x: 100, y: 40), tap: token(), scope: scope, allowsAction: { false })
        check(elsewhere == nil && onDisabled == nil && notAllowed == nil && session.targetToken == current.target,
              "a tap off any slider, on a disabled one or while the share may not act opens nothing and keeps the target")
        check(ScopedSliderHit.sliderIndex(roles: ["AXSlider", "AXGroup"]) == 0
              && ScopedSliderHit.sliderIndex(roles: ["AXValueIndicator", "AXSlider"]) == 1
              && ScopedSliderHit.sliderIndex(roles: ["AXValueIndicator", "AXGroup"]) == nil
              && ScopedSliderHit.sliderIndex(roles: ["AXButton", "AXSlider"]) == nil,
              "a slider is hit directly or through its own value indicator, nothing else")
        check(ScopedSliderReading.read(value: kCFBooleanTrue, minimum: NSNumber(value: 0), maximum: NSNumber(value: 1),
                                       allowed: nil) == nil
              && ScopedSliderReading.read(value: NSNumber(value: 5), minimum: NSNumber(value: 10), maximum: NSNumber(value: 0),
                                          allowed: nil) == nil
              && ScopedSliderReading.read(value: NSNumber(value: Double.nan), minimum: NSNumber(value: 0),
                                          maximum: NSNumber(value: 1), allowed: nil) == nil
              && ScopedSliderReading.read(value: NSNumber(value: 0), minimum: NSNumber(value: 0), maximum: NSNumber(value: 100),
                                          allowed: (0...64).map { NSNumber(value: Double($0)) }) == nil
              && ScopedSliderReading.read(value: NSNumber(value: 0), minimum: NSNumber(value: 0), maximum: NSNumber(value: 1),
                                          allowed: [NSNumber]())?.allowed == nil,
              "a boolean, unordered, non-finite or over-ticked slider is not offered; an empty allowed list is continuous")

        // The wire: a message that does not fit its op is dropped whole.
        func raw(_ object: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: object) }
        let t = token(), e = token()
        let good: [String: Any] = ["op": "open", "scope": scope, "target": t, "tap": e, "value": 1, "min": 0, "max": 2]
        func with(_ changes: [String: Any?]) -> Data {
            var object = good
            for (key, value) in changes { object[key] = value }
            return raw(object)
        }
        check(ScopedSlider.decode(raw(good)) != nil
              && ScopedSlider.decode(with(["edit": e])) == nil
              && ScopedSlider.decode(with(["min": 2])) == nil
              && ScopedSlider.decode(with(["value": 3])) == nil
              && ScopedSlider.decode(with(["allowed": [0, 2, 1]])) == nil
              && ScopedSlider.decode(with(["allowed": [1]])) == nil
              && ScopedSlider.decode(with(["label": String(repeating: "a", count: 81)])) == nil
              && ScopedSlider.decode(with(["target": t.uppercased()])) == nil
              && ScopedSlider.decode(with(["tap": nil])) == nil
              && ScopedSlider.decode(raw(["op": "set", "scope": scope, "target": t, "edit": e])) == nil
              && ScopedSlider.decode(raw(["op": "set", "scope": scope, "target": t, "edit": e, "value": 1, "min": 0])) == nil
              && ScopedSlider.decode(raw(["op": "result", "scope": scope, "target": t, "edit": e])) == nil
              && ScopedSlider.decode(raw(["op": "result", "scope": scope, "target": t, "edit": e, "status": "refused"])) != nil
              && ScopedSlider.decode(with(["label": String(repeating: "a", count: 2100)])) == nil
              && StreamMessageKind(rawValue: 219) == .scopedSlider,
              "kind 219 drops other ops' keys, unordered or out-of-range numbers, bad tokens, missing keys and long payloads")

        print(failures == 0 ? "scoped-slider: all passed" : "scoped-slider: \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
