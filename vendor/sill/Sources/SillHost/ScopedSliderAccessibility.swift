import ApplicationServices
import CoreGraphics
import Foundation
import StreamProtocol

/// The Accessibility side of `ScopedSliderSession` for one shared window: the hit test and path proof of
/// `ScopedAXActions` (every element on the path owned by the window's process, unprotected, up to that exact window),
/// an enabled `AXSlider` whose `AXValue` is settable, its `AXIdentifier`, its finite `AXValue`, `AXMinValue`,
/// `AXMaxValue` and `AXAllowedValues`, its `AXTitle` or `AXDescription`, and one `AXValue` write with Accessibility's
/// own answer. Each is its own call into the app's process, and none of them locks the control; `ScopedSliderSession`
/// orders and repeats them. Never a pointer event.
enum ScopedSliderAccessibility {
    @MainActor
    static func session(window: AXUIElement, pid: pid_t) -> ScopedSliderSession<AXUIElement> {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.12)
        func adjustable(_ slider: AXUIElement, _ access: ScopedAXAccess) -> Bool {
            access.readString(slider, kAXRoleAttribute) == (kAXSliderRole as String)
                && access.flag(slider, kAXEnabledAttribute) == true
                && ScopedAXAccess.settable(slider, kAXValueAttribute, prepare: access.prepare) == true
        }
        /// A value, or `.some(nil)` when the attribute is absent; nil when the read failed or timed out.
        func fetch(_ node: AXUIElement, _ attribute: String, _ access: ScopedAXAccess) -> CFTypeRef?? {
            guard access.prepare(node) else { return nil }
            var value: CFTypeRef?
            switch AXUIElementCopyAttributeValue(node, attribute as CFString, &value) {
            case .success: return .some(value)
            case .attributeUnsupported, .noValue: return .some(nil)
            default: return nil
            }
        }
        return ScopedSliderSession(io: ScopedSliderIO(
            slider: { point in
                let access = ScopedAXAccess()
                var hit: AXUIElement?
                guard access.prepare(app),
                      AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success,
                      let hit, let path = access.path(from: hit, through: window, pid: pid), path.count >= 2,
                      let index = ScopedSliderHit.sliderIndex(roles: path.prefix(2).map {
                          access.readString($0, kAXRoleAttribute)
                      }), index < path.count - 1, adjustable(path[index], access) else { return nil }
                return path[index]
            },
            stillAdjustable: { slider in
                // Window membership last: the app can move the control while its other properties are read.
                let access = ScopedAXAccess()
                return adjustable(slider, access) && access.path(from: slider, through: window, pid: pid) != nil
            },
            identity: { slider in
                let access = ScopedAXAccess()
                guard let raw = fetch(slider, kAXIdentifierAttribute, access) else { return nil }
                guard let raw else { return .unnamed }
                guard let name = raw as? String else { return nil }
                return name.isEmpty ? .unnamed : .named(name)
            },
            read: { slider in
                let access = ScopedAXAccess()
                guard let value = fetch(slider, kAXValueAttribute, access),
                      let minimum = fetch(slider, kAXMinValueAttribute, access),
                      let maximum = fetch(slider, kAXMaxValueAttribute, access),
                      let allowed = fetch(slider, "AXAllowedValues", access) else { return nil }
                return ScopedSliderReading.read(value: value, minimum: minimum, maximum: maximum, allowed: allowed)
            },
            label: { slider in
                let access = ScopedAXAccess()
                return [kAXTitleAttribute, kAXDescriptionAttribute].lazy
                    .compactMap { access.readString(slider, $0) }
                    .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            },
            write: { slider, value in
                let access = ScopedAXAccess()
                guard access.prepare(slider) else { return false }
                return AXUIElementSetAttributeValue(slider, kAXValueAttribute as CFString, NSNumber(value: value)) == .success
            }))
    }
}
