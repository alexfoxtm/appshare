// Renders the iOS alternate app icons at 1024 from the Icon Composer sources.
// The .icon folders keep the vector artwork (SVG layers) and icon.json's fill and layer order;
// the Settings picker previews and the AppIcon appiconset are the only other picture of them.
// Run from anywhere: swift scripts/render-ios-app-icons.swift

import AppKit
import CoreImage
import Foundation
import ImageIO

let repo = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()   // scripts
    .deletingLastPathComponent()   // repo root
let iconsDir = repo.appendingPathComponent("vendor/sill/iOSClient/AppIcons")
let catalog = repo.appendingPathComponent("vendor/sill/iOSClient/Assets.xcassets")
let size = 1024

func color(_ value: String) -> NSColor? {
    let parts = value.split(separator: ":", maxSplits: 1)
    guard parts.count == 2 else { return nil }
    let numbers = parts[1].split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
    guard numbers.count >= 3 else { return nil }
    let alpha = numbers.count > 3 ? numbers[3] : 1
    switch parts[0] {
    case "display-p3":
        return NSColor(displayP3Red: numbers[0], green: numbers[1], blue: numbers[2], alpha: alpha)
    default:
        return NSColor(srgbRed: numbers[0], green: numbers[1], blue: numbers[2], alpha: alpha)
    }
}

func fill(of json: [String: Any]) -> [String: Any] {
    if let fill = json["fill"] as? [String: Any] { return fill }
    if let specializations = json["fill-specializations"] as? [[String: Any]],
       let value = specializations.first?["value"] as? [String: Any] { return value }
    return [:]
}

func bitmapContext() -> CGContext? {
    CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
              bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
}

let rect = NSRect(x: 0, y: 0, width: size, height: size)
let ciContext = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
// icon.json stores a shadow's kind and opacity, not its geometry. A soft drop shadow under the
// shape, these fractions of the canvas, is the closest reading of those values.
let shadowBlur = CGFloat(size) * 0.01
let shadowOffset = CGFloat(size) * 0.005

/// The average colour of an image's visible pixels, for a layer-colour shadow.
func averageColor(of image: CGImage) -> NSColor {
    let ci = CIImage(cgImage: image)
    guard let output = CIFilter(name: "CIAreaAverage", parameters: [
        kCIInputImageKey: ci,
        kCIInputExtentKey: CIVector(cgRect: ci.extent),
    ])?.outputImage else { return .black }
    var pixel = [UInt8](repeating: 0, count: 4)
    ciContext.render(output, toBitmap: &pixel, rowBytes: 4,
                     bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                     format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    return NSColor(srgbRed: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255,
                   blue: CGFloat(pixel[2]) / 255, alpha: 1)
}

/// A blurred copy of the composite's silhouette in the shadow colour.
func shadowImage(of image: CGImage, kind: String) -> CGImage? {
    let tint = kind == "layer-color" ? averageColor(of: image) : .black
    guard let context = bitmapContext() else { return nil }
    context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
    context.setBlendMode(.sourceIn)
    context.setFillColor(tint.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: size, height: size))
    guard let silhouette = context.makeImage() else { return nil }
    let blurred = CIImage(cgImage: silhouette)
        .clampedToExtent()
        .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: shadowBlur])
        .cropped(to: CGRect(x: 0, y: 0, width: size, height: size))
    return ciContext.createCGImage(blurred, from: blurred.extent)
}

/// One group's visible layers, drawn back to front into their own transparent bitmap so the
/// group's shadow and translucency can apply to the group as a whole.
func composite(of group: [String: Any], at directory: URL) -> CGImage? {
    guard let context = bitmapContext() else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    for layer in (group["layers"] as? [[String: Any]] ?? []).reversed() {
        if layer["hidden"] as? Bool == true { continue }
        guard let name = layer["image-name"] as? String else { continue }
        let url = directory.appendingPathComponent("Assets").appendingPathComponent(name)
        guard let image = NSImage(contentsOf: url) else {
            FileHandle.standardError.write("missing \(url.path)\n".data(using: .utf8)!)
            continue
        }
        // Per-layer fill-specializations are dark-only today, so the light render uses the SVG's
        // own colours and they are not applied here.
        let opacity = layer["opacity"] as? Double ?? 1
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: opacity)
    }
    NSGraphicsContext.restoreGraphicsState()
    return context.makeImage()
}

func render(iconAt directory: URL) throws -> Data {
    let json = try JSONSerialization.jsonObject(
        with: Data(contentsOf: directory.appendingPathComponent("icon.json"))) as! [String: Any]
    // Draw with alpha, then flatten to opaque RGB: Home Screen icons must have no alpha channel.
    guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
        throw NSError(domain: "render-ios-app-icons", code: 3)
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)

    let background = fill(of: json)
    if let gradient = background["linear-gradient"] as? [String], gradient.count >= 2,
       let start = color(gradient[0]), let end = color(gradient[gradient.count - 1]) {
        var from = NSPoint(x: 0.5, y: CGFloat(size)), to = NSPoint(x: 0.5, y: 0)
        if let orientation = background["orientation"] as? [String: Any],
           let s = orientation["start"] as? [String: Any], let e = orientation["stop"] as? [String: Any],
           let sx = s["x"] as? Double, let sy = s["y"] as? Double,
           let ex = e["x"] as? Double, let ey = e["y"] as? Double {
            // icon.json measures from the top left; AppKit from the bottom left.
            from = NSPoint(x: sx * CGFloat(size), y: (1 - sy) * CGFloat(size))
            to = NSPoint(x: ex * CGFloat(size), y: (1 - ey) * CGFloat(size))
        }
        NSGradient(starting: start, ending: end)?.draw(from: from, to: to, options: [])
    } else if let solid = background["solid"] as? String, let c = color(solid) {
        c.setFill()
        rect.fill()
    } else {
        NSColor.black.setFill()
        rect.fill()
    }

    // Icon Composer lists groups and their layers front to back, so draw them in reverse.
    for group in (json["groups"] as? [[String: Any]] ?? []).reversed() {
        if group["hidden"] as? Bool == true { continue }
        guard let layers = composite(of: group, at: directory) else { continue }
        // Translucency keeps its value as alpha here; the frosted blur behind it is not in icon.json.
        var alpha = 1.0
        if let translucency = group["translucency"] as? [String: Any],
           translucency["enabled"] as? Bool == true,
           let value = translucency["value"] as? Double {
            alpha = 1 - value
        }
        if let shadow = group["shadow"] as? [String: Any],
           let kind = shadow["kind"] as? String, kind != "none",
           let opacity = shadow["opacity"] as? Double, opacity > 0,
           let shadow = shadowImage(of: layers, kind: kind) {
            context.saveGState()
            // A translucent group casts a lighter shadow.
            context.setAlpha(opacity * alpha)
            context.draw(shadow, in: rect.offsetBy(dx: 0, dy: -shadowOffset))
            context.restoreGState()
        }
        context.saveGState()
        context.setAlpha(alpha)
        context.draw(layers, in: rect)
        context.restoreGState()
    }
    NSGraphicsContext.restoreGraphicsState()
    guard let image = context.makeImage(),
          let data = CFDataCreateMutable(nil, 0),
          let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else {
        throw NSError(domain: "render-ios-app-icons", code: 1)
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        throw NSError(domain: "render-ios-app-icons", code: 2)
    }
    return data as Data
}

let contents = """
{
  "images" : [
    {
      "filename" : "%@.png",
      "idiom" : "universal",
      "platform" : "ios",
      "size" : "1024x1024"
    }
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}

"""

let names = try FileManager.default.contentsOfDirectory(atPath: iconsDir.path)
    .filter { $0.hasSuffix(".icon") }
    .sorted()
for name in names {
    let directory = iconsDir.appendingPathComponent(name)
    let icon = String(name.dropLast(".icon".count))
    let set = catalog.appendingPathComponent("\(icon).appiconset")
    try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
    try render(iconAt: directory).write(to: set.appendingPathComponent("\(icon).png"))
    try String(format: contents, icon).write(to: set.appendingPathComponent("Contents.json"),
                                             atomically: true, encoding: .utf8)
    print("\(icon).appiconset/\(icon).png")
}
