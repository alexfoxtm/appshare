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
    var enabled = true, inWindow = true
    var label: String?
    var snap: ((Double) -> Double)?
    var writes: [Double] = []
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
            read: { element in
                self.sliders[element].flatMap {
                    ScopedSliderReading.read(value: NSNumber(value: $0.value), minimum: NSNumber(value: $0.minimum),
                                             maximum: NSNumber(value: $0.maximum),
                                             allowed: $0.allowed.map { $0.map { NSNumber(value: $0) } })
                }
            },
            label: { self.sliders[$0]?.label },
            write: { element, value in
                guard let slider = self.sliders[element] else { return }
                slider.writes.append(value)
                slider.value = slider.snap?(value) ?? value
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
        check(stepped?.allowed == [0, 25, 50, 75, 100] && snapped?.status == .set && snapped?.value == 75
              && ticks.writes == [75] && unevenOpen?.allowed == [0, 1, 2, 5, 10] && unevenSet?.value == 5
              && uneven.writes == [5] && readback?.status == .set && readback?.value == 80 && coerce.writes == [81],
              "stepped and unevenly spaced sliders list their values and write one of them; a coerced value comes back as read")

        // Failure regression: nothing is written for a stale, changed, refused or foreign request.
        let fresh = FakeSlider(value: 40, track: 800...945)
        mac.sliders[5] = fresh
        let old = session.open(at: CGPoint(x: 850, y: 40), tap: token(), scope: scope, allowsAction: always)!
        let current = session.open(at: CGPoint(x: 850, y: 40), tap: token(), scope: scope, allowsAction: always)!
        let staleEdit = token()
        let stale = session.set(.set(scope: scope, target: old.target, edit: staleEdit, value: 60), scope: scope,
                                allowsAction: always)
        let outside = session.set(.set(scope: scope, target: current.target, edit: token(), value: 150), scope: scope,
                                  allowsAction: always)
        var calls = 0
        let lateRefusal = session.set(.set(scope: scope, target: current.target, edit: token(), value: 60), scope: scope,
                                      allowsAction: { calls += 1; return calls < 2 })
        let refused = session.set(.set(scope: scope, target: current.target, edit: token(), value: 60), scope: scope,
                                  allowsAction: { false })
        let foreign = session.set(.set(scope: token(), target: current.target, edit: token(), value: 60), scope: scope,
                                  allowsAction: always)
        fresh.maximum = 200
        let rescaled = session.set(.set(scope: scope, target: current.target, edit: token(), value: 60), scope: scope,
                                   allowsAction: always)
        fresh.maximum = 100
        fresh.enabled = false
        let disabled = session.set(.set(scope: scope, target: current.target, edit: token(), value: 60), scope: scope,
                                   allowsAction: always)
        fresh.enabled = true
        let offTick = session.open(at: CGPoint(x: 300, y: 40), tap: token(), scope: scope, allowsAction: always)!
        let between = session.set(.set(scope: scope, target: offTick.target, edit: token(), value: 30), scope: scope,
                                  allowsAction: always)
        check(stale == .result(scope: scope, target: old.target, edit: staleEdit, status: .refused, value: nil)
              && outside?.status == .refused && lateRefusal?.status == .refused && refused?.status == .refused
              && foreign == nil && rescaled?.status == .refused && disabled?.status == .refused
              && between?.status == .refused && between?.value == 75 && fresh.writes.isEmpty && ticks.writes == [75],
              "a replaced target, an out-of-range or off-tick value, a changed scale, a disabled slider, a refusal before "
                  + "the write and another scope write nothing")
        let elsewhere = session.open(at: CGPoint(x: 10, y: 40), tap: token(), scope: scope, allowsAction: always)
        fresh.enabled = false
        let onDisabled = session.open(at: CGPoint(x: 850, y: 40), tap: token(), scope: scope, allowsAction: always)
        let notAllowed = session.open(at: CGPoint(x: 100, y: 40), tap: token(), scope: scope, allowsAction: { false })
        check(elsewhere == nil && onDisabled == nil && notAllowed == nil && session.targetToken == offTick.target,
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
