import CoreGraphics
import CoreMedia
import CoreVideo

func buffer(_ size: CGSize) -> CVPixelBuffer {
    var result: CVPixelBuffer?
    precondition(CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA,
                                     [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &result) == kCVReturnSuccess)
    return result!
}

// A portrait pane pans into a letterbox. Mark the source pixels around the cursor's
// hotspot so flipping either image or drawing the pointer in full-frame coordinates fails.
let video = CGSize(width: 780, height: 400)
let fit = CGRect(x: 0, y: 100, width: 390, height: 200)
let crop = PictureInPicturePolicy.pixelCrop(visible: CGRect(x: 130, y: 65, width: 195, height: 100),
                                            fitted: fit, video: video)!
precondition(crop == CGRect(x: 260, y: 0, width: 390, height: 200))
let source = buffer(video), output = buffer(crop.size)
CVPixelBufferLockBaseAddress(source, [])
let bytes = CVPixelBufferGetBaseAddress(source)!.assumingMemoryBound(to: UInt32.self)
let stride = CVPixelBufferGetBytesPerRow(source) / 4
let blue: UInt32 = 0xff0000ff, green: UInt32 = 0xff00ff00, red: UInt32 = 0xffff0000
for y in 0..<400 {
    for x in 0..<780 {
        bytes[y * stride + x] = (390..<410).contains(x) && (70..<90).contains(y) ? green : blue
    }
}
CVPixelBufferUnlockBaseAddress(source, [])

let ctx = CGContext(data: nil, width: 8, height: 6, bitsPerComponent: 8, bytesPerRow: 32,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 6))
var cursor = PictureInPictureFrame.Cursor(point: CGPoint(x: 400.0 / 780.0, y: 0.2), image: ctx.makeImage()!,
                                         size: CGSize(width: 8, height: 6), hotspot: CGPoint(x: 3, y: 2))
func color(_ x: Int, _ y: Int) -> UInt32 {
    CVPixelBufferLockBaseAddress(output, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(output, .readOnly) }
    let rows = CVPixelBufferGetBaseAddress(output)!.assumingMemoryBound(to: UInt32.self)
    return rows[y * CVPixelBufferGetBytesPerRow(output) / 4 + x] | 0xff000000
}
precondition(PictureInPictureFrame.composite(source, crop: crop, into: output, cursor: cursor))
precondition(color(137, 78) == red && color(136, 78) == green && color(140, 84) == green && color(140, 120) == blue)
let sample = PictureInPictureFrame.immediateSample(output)!
let entries = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)! as NSArray
precondition((entries[0] as! NSDictionary)[kCMSampleAttachmentKey_DisplayImmediately] as? Bool == true)

// A pointer outside the crop disappears without pinning its tip against the edge.
cursor.point = .zero
precondition(PictureInPictureFrame.composite(source, crop: crop, into: output, cursor: cursor))
precondition(color(140, 80) == green && color(0, 0) == blue)
print("PiP cropped pixels, cursor hotspot, clipping and immediate sample passed")
