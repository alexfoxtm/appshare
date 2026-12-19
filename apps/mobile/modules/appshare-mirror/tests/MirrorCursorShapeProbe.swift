import Foundation

// Offline probe for the Mac's kind 14 cursor body: the host's
// CursorShapeBlob is hotspot x, hotspot y, width and height as big-endian
// Float32 Mac points, then one PNG. Kind 50 carries its standard flag. It
// opens no view, socket or image decoder.

@main
private struct MirrorCursorShapeProbe {
  private static var assertions = 0

  private static func check(_ condition: Bool, _ label: String) {
    assertions += 1
    precondition(condition, label)
  }

  private static func blob(
    hotspot: (Float, Float), size: (Float, Float),
    png: Data = MirrorCursorShape.pngSignature + Data([1, 2, 3])
  ) -> Data {
    var data = Data()
    for value in [hotspot.0, hotspot.1, size.0, size.1] {
      withUnsafeBytes(of: value.bitPattern.bigEndian) { data.append(contentsOf: $0) }
    }
    data.append(png)
    return data
  }

  private static func kind(_ json: String) -> MirrorCursorKind? {
    guard let data = json.data(using: .utf8) else { return nil }
    return try? JSONDecoder().decode(MirrorCursorKind.self, from: data)
  }

  static func main() {
    // A normal shape keeps every field exactly: the floats are Mac points and
    // the PNG starts right after the 16-byte header.
    let beam = blob(hotspot: (11, 15.5), size: (22, 31))
    let decoded = MirrorCursorShape.decode(beam)
    check(decoded?.hotspot == MirrorGeometry.Point(x: 11, y: 15.5), "the hotspot decodes")
    check(decoded?.size == MirrorGeometry.Size(width: 22, height: 31), "the size decodes")
    check(
      decoded?.png == MirrorCursorShape.pngSignature + Data([1, 2, 3]),
      "the PNG is the body after the header")

    // No PNG at all is not a shape, and neither is an empty body.
    check(MirrorCursorShape.decode(Data(blob(hotspot: (1, 1), size: (2, 2)).prefix(16))) == nil, "header only")
    check(MirrorCursorShape.decode(Data()) == nil, "empty")

    // Every unusable number is refused whole: the caller keeps the last shape.
    for (label, bad) in [
      ("NaN hotspot", blob(hotspot: (.nan, 0), size: (10, 10))),
      ("infinite hotspot", blob(hotspot: (0, .infinity), size: (10, 10))),
      ("NaN size", blob(hotspot: (0, 0), size: (.nan, 10))),
      ("zero width", blob(hotspot: (0, 0), size: (0, 10))),
      ("negative height", blob(hotspot: (0, 0), size: (10, -1))),
      ("oversize", blob(hotspot: (0, 0), size: (1025, 10))),
      ("hotspot outside", blob(hotspot: (11, 0), size: (10, 10))),
      ("negative hotspot", blob(hotspot: (-1, 0), size: (10, 10))),
    ] {
      check(MirrorCursorShape.decode(bad) == nil, label)
    }

    // The PNG signature is the one marker the host always gives; a body that
    // is not a PNG is kept out before any decoder sees it.
    check(
      MirrorCursorShape.decode(blob(hotspot: (0, 0), size: (10, 10), png: Data([0x89, 0x50]))) == nil,
      "a non-PNG body")
    check(
      MirrorCursorShape.decode(
        blob(hotspot: (0, 0), size: (10, 10), png: Data(repeating: 0, count: 64))) == nil,
      "a body without the signature")

    // The PNG bound is inclusive and excludes anything over it.
    let exact = MirrorCursorShape.pngSignature
      + Data(repeating: 0, count: MirrorCursorShape.maxPNGBytes - MirrorCursorShape.pngSignature.count)
    check(MirrorCursorShape.decode(blob(hotspot: (0, 0), size: (10, 10), png: exact)) != nil, "the PNG bound itself")
    let over = MirrorCursorShape.pngSignature
      + Data(repeating: 0, count: MirrorCursorShape.maxPNGBytes)
    check(MirrorCursorShape.decode(blob(hotspot: (0, 0), size: (10, 10), png: over)) == nil, "over the PNG bound")

    // Kind 50's flag is optional: absent is unknown (standard by the host's
    // own rule), false is an app's own cursor, and malformed is no flag.
    check(kind(#"{"standard":false}"#)?.standard == false, "an app-owned shape")
    check(kind(#"{"standard":true}"#)?.standard == true, "a standard shape")
    check(kind("{}")?.standard == nil, "an absent flag is unknown")
    check(kind("not json") == nil, "a malformed flag is dropped")

    print(
      "MIRROR CURSOR SHAPE PROBE: header, bounds, PNG signature and kind 50 flag passed (\(assertions) assertions)"
    )
  }
}
