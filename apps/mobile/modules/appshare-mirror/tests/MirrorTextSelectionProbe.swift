import UIKit

/// Offline probe for MirrorTextSelectionView. UIKit and VisionKit come from
/// Mac Catalyst:
///   tests/run-probes.sh --probe MirrorTextSelection
///
/// What only a device can prove is the system text selection on real pixels;
/// here the frame rules are checked: a shown still holds its frame, and every
/// drop event clears it at once, leaving no image and no analysis behind.
@main
struct MirrorTextSelectionProbe {
  static var assertions = 0

  static func check(_ condition: Bool, _ label: String) {
    assertions += 1
    precondition(condition, label)
  }

  static func image() -> CGImage {
    let data = Data([255, 0, 0, 255]) as CFData
    guard
      let provider = CGDataProvider(data: data),
      let image = CGImage(
        width: 1, height: 1, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    else { fatalError("no test image") }
    return image
  }

  static func main() {
    let view = MirrorTextSelectionView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
    check(!view.isShowing, "a fresh still is down")
    check(!view.holdsFrame, "a fresh still holds no frame")
    check(!view.handle(.left), "a drop with no still ends nothing")

    // Every privacy event clears the frame at once: no case may keep it.
    for event in MirrorTextSelectionEnd.allCases {
      check(
        view.show(image: image(), pictureFrame: CGRect(x: 10, y: 20, width: 300, height: 160)),
        "\(event): show")
      check(view.isShowing, "\(event): the still is up")
      check(view.holdsFrame, "\(event): the frame is held")
      check(view.handle(event), "\(event): the event ends it")
      check(!view.isShowing, "\(event): nothing stays up")
      check(!view.holdsFrame, "\(event): the frame is cleared")
      check(!view.handle(event), "\(event): a repeat is not a second end")
    }

    // One still at a time: a second show before an end is refused.
    check(view.show(image: image(), pictureFrame: .zero), "the still shows")
    check(!view.show(image: image(), pictureFrame: .zero), "a second show is refused")
    check(view.handle(.left), "the still ends")

    print("PASS mirror text selection: every drop clears the frame (\(assertions) assertions)")
  }
}
