import Foundation

/// AppShare: live touch dragging of one verified divider in the shared window (Claude's left sidebar), as a
/// foreground pointer drag on the Mac. A device says `Hello.scopedDivider` 1; a host then puts a `ScopedDivider`
/// in `WindowList.scopedDivider` only to the share's writing-granted recipient, only while the Mac is unlocked and
/// the divider is measured fresh. A device sends kind 205 (`ScopedDividerDrag`) only for the token its newest list
/// carries, and drops the descriptor (and any stroke under way, with a `cancel`) once a list arrives without it or
/// with another token.
///
/// Wire (frozen): `{"token":"<uuid>","x":0.18,"y":0.02,"width":0.01,"height":0.95}` in the list;
/// `{"token":"<uuid>","stroke":"<uuid>","phase":"begin|move|end|cancel","x":…,"y":…,"delta":…}` as kind 205.
/// Unknown keys are ignored; an unknown phase or a missing key drops the whole message.
public struct ScopedDivider: Codable, Sendable, Equatable {
    /// A lowercase UUID naming this grant, this window frame and this measured divider. It changes with any of them.
    public var token: String
    /// The divider's rectangle in the shared window, normalized to the window's width and height, half-open
    /// ([x, x + width) × [y, y + height)).
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    /// The generation a device says in `Hello.scopedDivider`.
    public static let generation = 1

    public init(token: String, x: Double, y: Double, width: Double, height: Double) {
        self.token = token; self.x = x; self.y = y; self.width = width; self.height = height
    }

    /// A descriptor a device may act on: a lowercase UUID token and a finite, non-empty rectangle inside the window.
    public var isValid: Bool {
        ScopedDividerDrag.isLowercaseUUID(token)
            && [x, y, width, height].allSatisfy(\.isFinite)
            && x >= 0 && y >= 0 && width > 0 && height > 0 && x + width <= 1 && y + height <= 1
    }

    /// Whether a normalized point lies in the rectangle (half-open).
    public func contains(x px: Double, y py: Double) -> Bool {
        px.isFinite && py.isFinite && px >= x && px < x + width && py >= y && py < y + height
    }
}

/// AppShare, device → host (kind 205): one step of a touch drag of the list's `ScopedDivider`. JSON, every key
/// required.
///
/// - `token`: the descriptor's token as the device last read it; any other is ignored.
/// - `stroke`: a lowercase UUID the device makes fresh for each finger-down; every step of that stroke names it.
/// - `phase`: `begin` once the finger has travelled the device's horizontal slop, then `move` steps, then one `end`
///   (which may carry the final delta) or one `cancel`. A tap that never passed the slop sends nothing.
/// - `x`, `y`: the finger-down anchor, normalized to the shared window, the same in every step of a stroke.
/// - `delta`: the cumulative horizontal displacement since finger-down, in shared-window widths (finite, within
///   [-1, 1]); positive is to the right. There is no vertical component: a host never moves the pointer vertically.
///
/// A host drives a normal left down, drags and up at a point it proved on the divider, clamps every step to the
/// divider's own range and the window, and releases (or puts the divider back on `cancel`) when the stroke ends,
/// times out, or anything about the share, the Mac or its pointer changes.
public struct ScopedDividerDrag: Codable, Sendable, Equatable {
    public enum Phase: String, Codable, Sendable, Equatable {
        case begin, move, end, cancel
    }

    public var token: String
    public var stroke: String
    public var phase: Phase
    public var x: Double
    public var y: Double
    public var delta: Double

    /// A host reads no longer payload.
    public static let maxPayloadBytes = 512

    public init(token: String, stroke: String, phase: Phase, x: Double, y: Double, delta: Double) {
        self.token = token; self.stroke = stroke; self.phase = phase; self.x = x; self.y = y; self.delta = delta
    }

    /// Well formed: lowercase UUIDs, a finite anchor inside the window, a finite delta within one window width.
    public var isValid: Bool {
        Self.isLowercaseUUID(token) && Self.isLowercaseUUID(stroke)
            && x.isFinite && y.isFinite && (0..<1).contains(x) && (0..<1).contains(y)
            && delta.isFinite && abs(delta) <= 1
    }

    static func isLowercaseUUID(_ text: String) -> Bool {
        UUID(uuidString: text).map { $0.uuidString.lowercased() == text } ?? false
    }
}
