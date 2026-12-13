import CoreGraphics
import Foundation
import ImageIO
import StreamProtocol
import UniformTypeIdentifiers

/// AppShare's interactive screen sign-in: one `picture` of Apple's lock screen from the framebuffer Screen Sharing sent
/// (ScreenSignInScreen). `scaled` runs on the relay's queue while it owns the framebuffer and copies it down to at most
/// `longSide` pixels on the long side, aspect kept; `jpeg` runs anywhere on that small copy and keeps the JPEG under
/// `ScreenSignIn.maxPictureBytes`, lowering the quality and then the size. Nothing is written to disk or logged.
enum ScreenSignInPicture {
    static let longSide = 1280
    static let qualities: [CGFloat] = [0.7, 0.55, 0.4, 0.3]

    /// The picture's size for a screen: the long side at most `limit`, the aspect kept, at least 1×1.
    static func size(width: Int, height: Int, limit: Int = longSide) -> (width: Int, height: Int) {
        let long = max(width, height)
        guard long > limit else { return (width, height) }
        let scale = Double(limit) / Double(long)
        return (max(1, Int((Double(width) * scale).rounded())), max(1, Int((Double(height) * scale).rounded())))
    }

    /// The framebuffer drawn down to the picture's size. Call only on the queue that owns `screen`, before it changes.
    static func scaled(_ screen: ScreenSignInScreen, limit: Int = longSide) -> CGImage? {
        guard let pixels = screen.pixels, !screen.failed else { return nil }
        let space = CGColorSpaceCreateDeviceRGB()
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        // The source wraps the framebuffer without a copy; it is drawn here, synchronously, into a new bitmap and never
        // kept, so the framebuffer may change (or be discarded) the moment this returns.
        let byteCount = screen.bytesPerRow * screen.height
        guard let provider = CGDataProvider(dataInfo: nil, data: pixels, size: byteCount, releaseData: { _, _, _ in }),
              let full = CGImage(width: screen.width, height: screen.height, bitsPerComponent: 8, bitsPerPixel: 32,
                                 bytesPerRow: screen.bytesPerRow, space: space, bitmapInfo: info, provider: provider,
                                 decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        let (w, h) = size(width: screen.width, height: screen.height, limit: limit)
        guard let small = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                    bitmapInfo: info.rawValue) else { return nil }
        small.interpolationQuality = .high
        small.draw(full, in: CGRect(x: 0, y: 0, width: w, height: h))
        return small.makeImage()
    }

    /// A JPEG of `image` under the cap (smaller and smaller if it must be); nil if none fits.
    static func jpeg(_ image: CGImage, cap: Int = ScreenSignIn.maxPictureBytes) -> Data? {
        var current: CGImage? = image
        while let img = current {
            for q in qualities {
                if let d = encode(img, quality: q), d.count <= cap { return d }
            }
            guard img.width > 320 || img.height > 320,
                  let smaller = shrink(img) else { return nil }
            current = smaller
        }
        return nil
    }

    private static func encode(_ image: CGImage, quality: CGFloat) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    private static func shrink(_ image: CGImage) -> CGImage? {
        let w = max(1, image.width * 3 / 4), h = max(1, image.height * 3 / 4)
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info.rawValue) else { return nil }
        c.interpolationQuality = .high
        c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return c.makeImage()
    }
}
