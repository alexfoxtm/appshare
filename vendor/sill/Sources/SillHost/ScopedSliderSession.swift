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

    /// On a continuous slider, two values closer than this are the same value. Never applied to listed values.
    var tolerance: Double { (maximum - minimum) * 1e-9 }

    /// The value a request names: itself inside the bounds when continuous, or exactly one of the allowed values (listed
    /// values can lie closer together than any tolerance, as `[0, 0.00000001, 100]` do). Nil when it names none.
    func accepted(_ requested: Double) -> Double? {
        guard requested.isFinite else { return nil }
        if let allowed { return allowed.first { $0 == requested } }
        guard requested >= minimum - tolerance, requested <= maximum + tolerance else { return nil }
        return min(max(requested, minimum), maximum)
    }

    /// The Mac already holds `requested`: exactly, for a listed value; within `tolerance` when continuous.
    func holds(_ requested: Double) -> Bool {
        allowed == nil ? abs(requested - value) <= tolerance : requested == value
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

/// A slider's own Accessibility identity (`AXIdentifier`), when its app gives one. An offer is bound to it as well as to
/// the retained element: an element the app reuses for another control is no longer the slider that was offered.
enum ScopedSliderIdentity: Equatable {
    case unnamed
    case named(String)
}

/// What the host reads and does to one slider of the shared window. The Accessibility adapter
/// (`ScopedSliderAccessibility`) supplies these; the check supplies fakes.
struct ScopedSliderIO<Element> {
    /// The slider a tap at this screen point reaches in the exact shared window: an enabled slider with a settable value,
    /// hit directly or through its value indicator. Nil for anything else.
    var slider: (CGPoint) -> Element?
    /// The element is still that: an enabled slider with a settable value, and then, read last, still on a path through
    /// the exact shared window.
    var stillAdjustable: (Element) -> Bool
    /// Nil when it cannot be read.
    var identity: (Element) -> ScopedSliderIdentity?
    var read: (Element) -> ScopedSliderReading?
    var label: (Element) -> String?
    /// One `AXValue` write: true only when Accessibility reports it done. What the Mac then holds is read back.
    var write: (Element, Double) -> Bool
}

/// AppShare: one share's native slider adjustment (kind 219, `ScopedSlider`). A tagged App Windows release that lands
/// on a slider opens it (`open`), and the device's `set` writes it once (`set`). One target at a time: a new open
/// replaces it, and the share's adapter (with this session) is replaced with the window. A target that is no longer
/// the control offered, or whose write failed or could not be read back, is retired: later sets for it are refused.
///
/// Accessibility offers no transaction across processes: every property read and the write are separate calls, and the
/// app can change the control between any two of them. So each set of numbers is used only when the control was still
/// the one offered (`current`) both before and after reading them (`reading`). Right before the setter, the host's
/// grant check (which reads the window server for the window's live bounds, and so can block) runs first, and then,
/// last, that same proof, with exact-window membership read after the identity and the enabled and settable state.
/// The session runs on the main actor without suspending, so no grant change is handled between that grant check and
/// the write. A change to the control after its last read is caught by the readback, which then confirms nothing and
/// retires the target.
@MainActor
final class ScopedSliderSession<Element> {
    private struct Target {
        let token: String
        let element: Element
        let identity: ScopedSliderIdentity
        let opened: ScopedSliderReading
    }

    private var target: Target?
    /// Every edit a set has named, written or not: each is answered once and writes at most once.
    private var edits: Set<String> = []
    private let io: ScopedSliderIO<Element>

    init(io: ScopedSliderIO<Element>) {
        self.io = io
    }

    var targetToken: String? { target?.token }

    /// Retires the target (the share paused, refits, stops or may no longer act): later sets for it are refused.
    func forget() { target = nil }

    /// The open message for a release at `point` tagged `tap`, or nil (and the old target kept) when it does not reach
    /// an adjustable slider with a readable scale. Nothing is pressed, clicked or written; the point never supplies a
    /// value.
    func open(at point: CGPoint, tap: String, scope: String, allowsAction: () -> Bool) -> ScopedSlider? {
        guard allowsAction(), ScopedFieldEdit.isValidToken(tap), ScopedFieldEdit.isValidToken(scope),
              let element = io.slider(point), let identity = io.identity(element),
              let reading = self.reading(element, identity, scale: nil), allowsAction() else { return nil }
        let label = io.label(element).map { SafeText.label($0, limit: ScopedSlider.maxLabelCharacters) }
        let token = UUID().uuidString.lowercased()
        let message = ScopedSlider.open(scope: scope, target: token, tap: tap, value: reading.value,
                                        minimum: reading.minimum, maximum: reading.maximum, allowed: reading.allowed,
                                        label: label?.isEmpty == false ? label : nil)
        guard message.isValid else { return nil }
        target = Target(token: token, element: element, identity: identity, opened: reading)
        return message
    }

    /// Still the control offered: the same Accessibility identity, an enabled slider with a settable value, and, read
    /// last of all, on a path through the exact shared window.
    private func current(_ element: Element, _ identity: ScopedSliderIdentity) -> Bool {
        io.identity(element) == identity && io.stillAdjustable(element)
    }

    /// The slider's numbers, read between two `current` checks so they are the offered control's in the exact window.
    /// Nil when either check fails, the numbers are unreadable, or (given `scale`) its bounds or allowed values changed.
    private func reading(_ element: Element, _ identity: ScopedSliderIdentity,
                         scale: ScopedSliderReading?) -> ScopedSliderReading? {
        guard current(element, identity), let numbers = io.read(element),
              scale.map(numbers.sameScale) ?? true, current(element, identity) else { return nil }
        return numbers
    }

    /// The result for a device's `set`, or nil when it is not a `set` for this scope or its edit was seen before.
    /// Writes at most once, and only to the target the open named, on the same scale. Right before the setter the
    /// action must be allowed, and then, after every other read, the control must still be current. A value the Mac
    /// already holds writes nothing. The result carries Accessibility's own answer: a failed write is refused. A write
    /// whose value cannot be read back from the same control, in the same window and on the same scale, is `set` without
    /// a value, which the device must not show as confirmed. Both retire the target. Nothing is retried.
    func set(_ request: ScopedSlider, scope: String, allowsAction: () -> Bool) -> ScopedSlider? {
        guard request.op == .set, request.scope == scope, let edit = request.edit, let requested = request.value,
              edits.insert(edit).inserted else { return nil }
        func reply(_ status: ScopedSlider.Status, _ value: Double?) -> ScopedSlider {
            ScopedSlider.result(scope: scope, target: request.target, edit: edit, status: status, value: value)
        }
        func retire(_ status: ScopedSlider.Status) -> ScopedSlider {
            self.target = nil
            return reply(status, nil)
        }
        guard let target, target.token == request.target else { return reply(.refused, nil) }
        guard allowsAction(), let live = reading(target.element, target.identity, scale: target.opened) else {
            return retire(.refused)
        }
        guard let value = live.accepted(requested) else { return reply(.refused, live.value) }
        if live.holds(value) { return reply(.unchanged, live.value) }
        guard allowsAction(), current(target.element, target.identity) else { return retire(.refused) }
        guard io.write(target.element, value) else { return retire(.refused) }
        guard let after = reading(target.element, target.identity, scale: target.opened) else { return retire(.set) }
        return reply(.set, after.value)
    }
}
