import Foundation

/// AppShare, both ways (kind 219): a native adjustment of one Mac slider in the shared App Windows window.
///
/// A device says `Hello.scopedSlider` 1 together with `Hello.scopedFieldTap` 1. A host then lists
/// `WindowList.scopedSlider` 1 beside `fieldTapScope` only to the share's writing recipient. When that device's tagged
/// left release lands on an enabled slider with a writable value in the exact shared window, the host answers with
/// `open` instead of any click; the device shows its own adjustable control at the Mac's value, previews a drag
/// locally, and on release sends one `set`. The host revalidates the same slider and grant, writes `AXValue` once,
/// reads it back and answers `result` with what the Mac holds, which can differ from the request when it snaps.
///
/// Wire (JSON, at most `maxPayloadBytes`, unknown keys ignored):
/// - host → device `{"op":"open","scope":S,"target":T,"tap":P,"value":v,"min":a,"max":b,"allowed":[…]?,"label":"…"?}`
/// - device → host `{"op":"set","scope":S,"target":T,"edit":E,"value":v}`
/// - host → device `{"op":"result","scope":S,"target":T,"edit":E,"status":"set|unchanged|refused","value":v?}`
///
/// `scope` is the list's `fieldTapScope`; `target` is the host's fresh lowercase UUID for one open; `tap` echoes the
/// `fieldTap` token of the release that opened it; `edit` is the device's fresh lowercase UUID for one `set`, echoed by
/// its `result`. A message whose keys do not fit its op is dropped whole.
public struct ScopedSlider: Codable, Equatable, Sendable {
    /// What `Hello.scopedSlider` and `WindowList.scopedSlider` say.
    public static let generation = 1
    public static let maxPayloadBytes = 2048
    /// More discrete values than this are not offered: the host keeps the tap's earlier behaviour.
    public static let maxAllowedValues = 64
    public static let maxLabelCharacters = 80

    public enum Op: String, Codable, Sendable { case open, set, result }

    public enum Status: String, Codable, Sendable {
        /// Accessibility reported the one write done; `value` is the Mac's readback. Without `value` the readback
        /// failed: what the Mac holds is unknown, the device must not show any value as confirmed, and the host has
        /// retired the target.
        case set
        /// The request equalled the Mac's value: nothing was written.
        case unchanged
        /// Nothing was written: the slider, share or grant changed, the value is not one it accepts now, or
        /// Accessibility refused the write. A host answers each `edit` once; it ignores the edit's repeats.
        case refused
    }

    public let op: Op
    public let scope: String
    public let target: String
    /// `open`: the opening release's `fieldTap` token.
    public let tap: String?
    /// `set` and `result`: the device's token for one release.
    public let edit: String?
    /// `open`: the Mac's value. `set`: the requested value. `result`: the Mac's readback, absent when unreadable.
    public let value: Double?
    /// `open`: the slider's finite bounds, `minimum < maximum`.
    public let minimum: Double?
    public let maximum: Double?
    /// `open`, optional: the only values the slider accepts, strictly increasing inside the bounds. Absent: continuous.
    public let allowed: [Double]?
    /// `open`, optional: the slider's own title or description.
    public let label: String?
    /// `result`: what the host did.
    public let status: Status?

    private enum CodingKeys: String, CodingKey {
        case op, scope, target, tap, edit, value, minimum = "min", maximum = "max", allowed, label, status
    }

    private init(op: Op, scope: String, target: String, tap: String? = nil, edit: String? = nil, value: Double?,
                 minimum: Double? = nil, maximum: Double? = nil, allowed: [Double]? = nil, label: String? = nil,
                 status: Status? = nil) {
        self.op = op; self.scope = scope; self.target = target; self.tap = tap; self.edit = edit; self.value = value
        self.minimum = minimum; self.maximum = maximum; self.allowed = allowed; self.label = label; self.status = status
    }

    public static func open(scope: String, target: String, tap: String, value: Double, minimum: Double, maximum: Double,
                            allowed: [Double]?, label: String?) -> Self {
        Self(op: .open, scope: scope, target: target, tap: tap, value: value, minimum: minimum, maximum: maximum,
             allowed: allowed, label: label)
    }

    public static func set(scope: String, target: String, edit: String, value: Double) -> Self {
        Self(op: .set, scope: scope, target: target, edit: edit, value: value)
    }

    public static func result(scope: String, target: String, edit: String, status: Status, value: Double?) -> Self {
        Self(op: .result, scope: scope, target: target, edit: edit, value: value, status: status)
    }

    /// Well formed for its op: lowercase UUID tokens where that op has them and no other op's keys; finite values;
    /// an open's bounds ordered with its value inside, its allowed values (2…`maxAllowedValues`) strictly increasing
    /// inside them, and a label of at most `maxLabelCharacters` that is not empty.
    public var isValid: Bool {
        guard ScopedFieldEdit.isValidToken(scope), ScopedFieldEdit.isValidToken(target),
              value.map(\.isFinite) ?? true else { return false }
        switch op {
        case .open:
            guard edit == nil, status == nil, let tap, ScopedFieldEdit.isValidToken(tap),
                  let value, let minimum, let maximum, minimum.isFinite, maximum.isFinite, minimum < maximum,
                  value >= minimum, value <= maximum else { return false }
            if let allowed {
                guard (2...Self.maxAllowedValues).contains(allowed.count),
                      allowed.allSatisfy({ $0.isFinite && $0 >= minimum && $0 <= maximum }),
                      zip(allowed, allowed.dropFirst()).allSatisfy({ $0 < $1 }) else { return false }
            }
            if let label { return !label.isEmpty && label.count <= Self.maxLabelCharacters }
            return true
        case .set:
            return tap == nil && status == nil && minimum == nil && maximum == nil && allowed == nil && label == nil
                && edit.map(ScopedFieldEdit.isValidToken) == true && value != nil
        case .result:
            return tap == nil && minimum == nil && maximum == nil && allowed == nil && label == nil
                && edit.map(ScopedFieldEdit.isValidToken) == true && status != nil
        }
    }

    /// Nil unless the payload is at most `maxPayloadBytes` and well formed for its op.
    public static func decode(_ payload: Data) -> Self? {
        guard payload.count <= maxPayloadBytes, let message = Wire.decode(Self.self, from: payload),
              message.isValid else { return nil }
        return message
    }

    public var encoded: Data { Wire.encode(self) }
}
