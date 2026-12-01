import Accelerate
import CoreGraphics
import QuartzCore
import VideoToolbox

/// Produces zoomed samples for the existing AVKit playback layer. All calls are serialized
/// with the inline renderer. The decoder starts at a keyframe and belongs to one displayed format.
final class PictureInPictureFrame {
    struct Cursor {
        var point: CGPoint?
        var image: CGImage
        var size: CGSize
        var hotspot: CGPoint
    }

    private let decoder: VTDecompressionSession
    private let crop: CGRect        // source pixels, top-left origin
    private let pool: CVPixelBufferPool
    private(set) var lastImage: CVPixelBuffer?
    var cursor: Cursor
    var redrawPending = false
    private(set) var nextDisplayTime: CFTimeInterval = 0

    init?(format: CMVideoFormatDescription, crop: CGRect, cursor: Cursor) {
        self.crop = crop
        self.cursor = cursor
        let scale = min(1, 960 / max(crop.width, crop.height))
        let output = CGSize(width: max(1, (crop.width * scale).rounded()), height: max(1, (crop.height * scale).rounded()))
        let attributes: [CFString: Any] = [kCVPixelBufferWidthKey: Int(output.width),
                                           kCVPixelBufferHeightKey: Int(output.height),
                                           kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                                           kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
        var buffers: CVPixelBufferPool?
        guard CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &buffers) == kCVReturnSuccess,
              let buffers else { return nil }
        pool = buffers
        var session: VTDecompressionSession?
        let hardware = [kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: true] as CFDictionary
        let surfaces: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
                                          kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA]
        guard VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: hardware,
                                          imageBufferAttributes: surfaces as CFDictionary, outputCallback: nil,
                                          decompressionSessionOut: &session) == noErr, let session else { return nil }
        decoder = session
    }

    deinit { VTDecompressionSessionInvalidate(decoder) }

    func decode(_ sample: CMSampleBuffer) -> Bool {
        // Without asynchronous decompression or temporal processing the handler completes before return.
        var decoded: CVPixelBuffer?
        let status = VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample, flags: [], infoFlagsOut: nil) {
            status, _, image, _, _ in
            if status == noErr { decoded = image }
        }
        lastImage = decoded
        return status == noErr && decoded != nil
    }

    func sample() -> CMSampleBuffer? {
        guard let lastImage else { return nil }
        var buffer: CVPixelBuffer?
        let limit = [kCVPixelBufferPoolAllocationThresholdKey: 4] as CFDictionary
        guard CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, limit, &buffer) == kCVReturnSuccess,
              let buffer else { return nil }
        nextDisplayTime = CACurrentMediaTime() + 1.0 / 30
        guard Self.composite(lastImage, crop: crop, into: buffer, cursor: cursor) else { return nil }
        return Self.immediateSample(buffer)
    }

    /// vImage reads the cropped rows directly. Both the resize and sprite draw are CPU operations
    /// because the owning app can be in the background for the full lifetime of PiP.
    static func composite(_ source: CVPixelBuffer, crop: CGRect, into output: CVPixelBuffer, cursor: Cursor) -> Bool {
        let width = CVPixelBufferGetWidth(source), height = CVPixelBufferGetHeight(source)
        let outWidth = CVPixelBufferGetWidth(output), outHeight = CVPixelBufferGetHeight(output)
        guard !crop.isEmpty, CGRect(x: 0, y: 0, width: width, height: height).contains(crop),
              CVPixelBufferGetPixelFormatType(source) == kCVPixelFormatType_32BGRA,
              CVPixelBufferGetPixelFormatType(output) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(source, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
        guard CVPixelBufferLockBaseAddress(output, []) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(output, []) }
        guard let src = CVPixelBufferGetBaseAddress(source), let dst = CVPixelBufferGetBaseAddress(output) else { return false }
        let stride = CVPixelBufferGetBytesPerRow(source)
        var roi = vImage_Buffer(data: src.advanced(by: Int(crop.minY) * stride + Int(crop.minX) * 4),
                                height: vImagePixelCount(crop.height), width: vImagePixelCount(crop.width), rowBytes: stride)
        var out = vImage_Buffer(data: dst, height: vImagePixelCount(outHeight), width: vImagePixelCount(outWidth),
                                rowBytes: CVPixelBufferGetBytesPerRow(output))
        guard vImageScale_ARGB8888(&roi, &out, nil, vImage_Flags(kvImageNoFlags)) == kvImageNoError else { return false }
        let space = CVImageBufferGetColorSpace(source)?.takeUnretainedValue() ?? CGColorSpaceCreateDeviceRGB()
        CVBufferSetAttachment(output, kCVImageBufferCGColorSpaceKey, space, .shouldPropagate)
        guard let point = cursor.point else { return true }
        let outputSize = CGSize(width: outWidth, height: outHeight)
        let tip = PictureInPicturePolicy.cursorPosition(point, video: CGSize(width: width, height: height),
                                                        crop: crop, output: outputSize)
        let scale = outputSize.width / 390
        let glyph = CGRect(x: tip.x - cursor.hotspot.x * scale,
                           y: outputSize.height - tip.y - (cursor.size.height - cursor.hotspot.y) * scale,
                           width: cursor.size.width * scale, height: cursor.size.height * scale)
        guard glyph.intersects(CGRect(origin: .zero, size: outputSize)) else { return true }
        let bitmap = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        guard let ctx = CGContext(data: dst, width: outWidth, height: outHeight, bitsPerComponent: 8,
                                  bytesPerRow: out.rowBytes, space: space, bitmapInfo: bitmap) else { return false }
        ctx.draw(cursor.image, in: glyph)
        return true
    }

    static func immediateSample(_ image: CVPixelBuffer) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: image,
                                                           formatDescriptionOut: &format) == noErr, let format else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: image, formatDescription: format,
                                                        sampleTiming: &timing, sampleBufferOut: &sample) == noErr,
              let sample, let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) else { return nil }
        let entries = attachments as NSArray
        guard let first = entries.firstObject as? NSMutableDictionary else { return nil }
        first[kCMSampleAttachmentKey_DisplayImmediately as String] = true
        return sample
    }
}
