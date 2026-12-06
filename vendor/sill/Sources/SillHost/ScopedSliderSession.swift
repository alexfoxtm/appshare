import CoreGraphics
import Foundation
import StreamProtocol

/// A slider's numbers as the Mac reports them: finite bounds with `minimum < maximum`, the value inside them, and the
/// only values it accepts when it lists them (`AXAllowedValues`, 2…`ScopedSlider.maxAllowedValues`, strictly increasing
/// inside the bounds). Nil `allowed`: continuous.
struct ScopedSliderReading: Equatable {
    let value: Double
    let minimum: Double
    let maximum: Double
    let allowed: [Double]?

    /// From Accessibility's raw values (numbers, and an array of numbers or nothing for the allowed values). Nil when
    /// any is missing or not finite, the bounds are not ordered, the value is outside them, or the allowed values are
    /// too many, out of bounds or not strictly increasing: such a slider is not offered.
    static func read(value: Any?, minimum: Any?, maximum: Any?, allowed: Any?) -> Self? {
        func number(_ raw: Any?) -> Double? {
            guard let raw = raw as? NSNumber, CFGetTypeID(raw) != CFBooleanGetTypeID() else { return nil }
            let value = raw.doubleValue
            return value.isFinite ? value : nil
        }
        guard let value = number(value), let minimum = number(minimum), let maximum = number(maximum),
              minimum < maximum, value >= minimum, value <= maximum else { return nil }
        var list: [Double]?
        if let raw = allowed {
            guard let items = raw as? [Any] else { return nil }
            let numbers = items.compactMap(number)
            guard numbers.count == items.count else { return nil }
            if !numbers.isEmpty {
                guard (2...ScopedSlider.maxAllowedValues).contains(numbers.count),
                      numbers.allSatisfy({ $0 >= minimum && $0 <= maximum }),
                      zip(numbers, numbers.dropFirst()).allSatisfy({ $0 < $1 }) else { return nil }
                list = numbers
            }
        }
        return Self(value: value, minimum: minimum, maximum: maximum, allowed: list)
    }

    /// Two values closer than this are the same value.
    var tolerance: Double { (maximum - minimum) * 1e-9 }

    /// The value a request names: itself inside the bounds when continuous, or the one allowed value within tolerance.
    /// Nil when it names none.
    func accepted(_ requested: Double) -> Double? {
        guard requested.isFinite, requested >= minimum - tolerance, requested <= maximum + tolerance else { return nil }
        guard let allowed else { return min(max(requested, minimum), maximum) }
        return allowed.first { abs($0 - requested) <= tolerance }
    }

    /// The same slider for a write the device chose against `self`: the same bounds and allowed values.
    func sameScale(as other: Self) -> Bool {
        minimum == other.minimum && maximum == other.maximum && allowed == other.allowed
    }
}

/// Which element of a tap's hit path (leaf first) is the slider it adjusts: the leaf when it is an `AXSlider`, or the
/// leaf's parent when the leaf is that slider's `AXValueIndicator` (its thumb). Nil for anything else.
enum ScopedSliderHit {
    static func sliderIndex(roles: [String?]) -> Int? {
        if roles.first == "AXSlider" { return 0 }
        if roles.count >= 2, roles[0] == "AXValueIndicator", roles[1] == "AXSlider" { return 1 }
        return nil
    }
}

/// What the host reads and does to one slider of the shared window. The Accessibility adapter
/// (`ScopedSliderAccessibility`) supplies these; the check supplies fakes.
struct ScopedSliderIO<Element> {
    /// The slider a tap at this screen point reaches in the exact shared window: an enabled slider with a settable value,
    /// hit directly or through its value indicator. Nil for anything else.
    var slider: (CGPoint) -> Element?
    /// The element is still that: still on a path through the shared window, still an enabled slider with a settable
    /// value.
    var stillAdjustable: (Element) -> Bool
    var read: (Element) -> ScopedSliderReading?
    var label: (Element) -> String?
    /// One `AXValue` write. Its answer is not trusted; the value read back is.
    var write: (Element, Double) -> Void
}

/// AppShare: one share's native slider adjustment (kind 219, `ScopedSlider`). A tagged App Windows release that lands
/// on a slider opens it (`open`), and the device's `set` writes it once (`set`). One target at a time: a new open
/// replaces it, and the share's adapter (with this session) is replaced with the window.
@MainActor
final class ScopedSliderSession<Element> {
    private struct Target {
        let token: String
        let element: Element
        let opened: ScopedSliderReading
    }

    private var target: Target?
    private let io: ScopedSliderIO<Element>

    init(io: ScopedSliderIO<Element>) {
        self.io = io
    }

    var targetToken: String? { target?.token }

    func forget() { target = nil }

    /// The open message for a release at `point` tagged `tap`, or nil (and the old target kept) when it does not reach
    /// an adjustable slider with a readable scale. Nothing is pressed, clicked or written; the point never supplies a
    /// value.
    func open(at point: CGPoint, tap: String, scope: String, allowsAction: () -> Bool) -> ScopedSlider? {
        guard allowsAction(), ScopedFieldEdit.isValidToken(tap), ScopedFieldEdit.isValidToken(scope),
              let element = io.slider(point), let reading = io.read(element), allowsAction() else { return nil }
        let label = io.label(element).map { SafeText.label($0, limit: ScopedSlider.maxLabelCharacters) }
        let token = UUID().uuidString.lowercased()
        let message = ScopedSlider.open(scope: scope, target: token, tap: tap, value: reading.value,
                                        minimum: reading.minimum, maximum: reading.maximum, allowed: reading.allowed,
                                        label: label?.isEmpty == false ? label : nil)
        guard message.isValid else { return nil }
        target = Target(token: token, element: element, opened: reading)
        return message
    }

    /// The result for a device's `set`, or nil when it is not a `set` for this scope. Writes at most once, and only to
    /// the target the open named, still adjustable on the same scale, with the action allowed right before the write.
    /// A value equal to the Mac's writes nothing. Every refusal writes nothing and is not retried.
    func set(_ request: ScopedSlider, scope: String, allowsAction: () -> Bool) -> ScopedSlider? {
        guard request.op == .set, request.scope == scope, let edit = request.edit, let requested = request.value else {
            return nil
        }
        func reply(_ status: ScopedSlider.Status, _ value: Double?) -> ScopedSlider {
            ScopedSlider.result(scope: scope, target: request.target, edit: edit, status: status, value: value)
        }
        guard let target, target.token == request.target else { return reply(.refused, nil) }
        guard allowsAction(), io.stillAdjustable(target.element), let live = io.read(target.element) else {
            return reply(.refused, nil)
        }
        guard live.sameScale(as: target.opened), let value = live.accepted(requested) else {
            return reply(.refused, live.value)
        }
        if abs(value - live.value) <= live.tolerance { return reply(.unchanged, live.value) }
        guard allowsAction() else { return reply(.refused, live.value) }
        io.write(target.element, value)
        return reply(.set, io.read(target.element)?.value)
    }
}
