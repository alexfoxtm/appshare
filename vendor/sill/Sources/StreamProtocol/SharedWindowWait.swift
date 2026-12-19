import Foundation

/// Why a shared window's picture is waiting (#390): the window is still open, but off screen, so
/// the share, its grant and the connection stay and only the picture waits. A nil reason says the
/// window is back and the picture resumes without a new grant. Kind 226 carries it; an older
/// client maps the kind to `.unknown` and skips it, keeping its frozen picture as before.
public struct SharedWindowWait: Codable, Equatable, Sendable {
    public enum Reason: String, Codable, Equatable, Sendable {
        /// The window is minimized.
        case minimized
        /// The window is on another Space: not minimized, and its app is not hidden.
        case otherSpace
        /// The window's app is hidden.
        case appHidden
    }

    /// The reason the picture waits; nil when the window is back.
    public let reason: Reason?

    public init(reason: Reason?) {
        self.reason = reason
    }
}
