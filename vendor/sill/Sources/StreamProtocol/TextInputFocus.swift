import Foundation

/// Host → device (kind 225, issue #398): where the Mac's text focus is, so a phone opens its
/// keyboard when the shared display or window's focused control takes text, and closes it when
/// focus leaves text. The Mac judges it against what it shares; the frame is in that source's own
/// space (its top-left corner is 0,0), in points, the space the Mac's cursor positions use.
///
/// JSON: `{"type":"textInputFocus","editable":true,"frame":{"x":12,"y":80,"width":240,"height":22}}`.
/// As everywhere (HostSettings.swift's rules): strings, not enums; every field but `editable`
/// optional; an older device that does not know the kind skips it whole.
public struct TextInputFocus: Codable, Equatable, Sendable {
    public struct Frame: Codable, Equatable, Sendable {
        public let x: Double
        public let y: Double
        public let width: Double
        public let height: Double

        public init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }

        /// A rectangle the wire may carry: finite, non-negative size, and bounded so a bad one
        /// cannot overflow a client's layout.
        public var isValid: Bool {
            [x, y, width, height].allSatisfy { $0.isFinite && abs($0) <= 1_000_000 }
                && width >= 0 && height >= 0
        }
    }

    public static let typeName = "textInputFocus"

    /// Always `textInputFocus`: the message's own name, so a client that reads raw JSON can tell it.
    public let type: String
    /// The focused element takes text: a text field, area, combo box, search field, an element
    /// macOS marks editable, or a terminal's view.
    public let editable: Bool
    /// The focused element's (or its caret's) frame on the shared source, clipped to it. Nil when
    /// `editable` is false, or when the frame could not be read.
    public let frame: Frame?

    public init(editable: Bool, frame: Frame? = nil) {
        type = Self.typeName
        self.editable = editable
        self.frame = frame
    }

    private enum CodingKeys: String, CodingKey { case type, editable, frame }

    /// A host of a later build may leave `type` out; a frame it cannot parse is no frame.
    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        type = (try? fields.decode(String.self, forKey: .type)) ?? Self.typeName
        editable = try fields.decode(Bool.self, forKey: .editable)
        frame = try? fields.decodeIfPresent(Frame.self, forKey: .frame)
    }

    /// A payload a device may act on: bounded, and a frame only with a valid rectangle.
    public static func decode(_ payload: Data) -> Self? {
        guard payload.count <= 512, let message = Wire.decode(Self.self, from: payload),
              message.frame.map({ $0.isValid }) ?? true else { return nil }
        return message
    }
}
