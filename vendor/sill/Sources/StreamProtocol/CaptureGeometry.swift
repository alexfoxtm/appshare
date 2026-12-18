import Foundation
import CoreGraphics

/// Kind 224, host → device: the mapping from the shared window's picture to the canvas it is drawn
/// on (issue #340). Sent only when it changes, right before the first frame captured under it, on
/// the ordered stream. A device that never receives one behaves as it always did.
///
/// The generation is a counter: every change to the canvas rectangle, to W's rectangle inside it,
/// to a companion, or to the encoded pixel size starts a new one. A window move that keeps the
/// size counts. A device stamps each touch with the generation of the frame it saw at touch-down
/// and sends fractions of that frame's canvas; the host drops a press, move or scroll from an older
/// generation and always delivers a release.
public struct CaptureGeometry: Codable, Hashable, Sendable {
    /// `Hello.captureGeometry` and `WindowList.captureGeometry` from a peer that takes kind 224.
    public static let capability = 1

    /// A rectangle in Mac points, in the window server's global coordinates (the canvas's) or in
    /// the canvas's own (the shared window's and each companion's).
    public struct Rect: Codable, Hashable, Sendable {
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double

        public init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x; self.y = y; self.width = width; self.height = height
        }

        public init(_ rect: CGRect) {
            self.init(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
        }

        public var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    }

    public enum Kind: String, Codable, Hashable, Sendable {
        case sheet, popup, modal
    }

    public struct Companion: Codable, Hashable, Sendable {
        public var kind: Kind
        /// Inside the canvas, in points.
        public var rect: Rect

        public init(kind: Kind, rect: Rect) {
            self.kind = kind; self.rect = rect
        }
    }

    public var generation: UInt32
    /// The canvas in Mac points, global.
    public var canvas: Rect
    /// W's rectangle inside the canvas, in points from the canvas's origin.
    public var shared: Rect
    public var companions: [Companion]
    /// The encoded picture's size in pixels.
    public var pixelWidth: Int
    public var pixelHeight: Int

    public init(generation: UInt32, canvas: CGRect, shared: CGRect, companions: [Companion],
                pixelWidth: Int, pixelHeight: Int) {
        self.generation = generation
        self.canvas = Rect(canvas)
        self.shared = Rect(shared)
        self.companions = companions
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }
}
