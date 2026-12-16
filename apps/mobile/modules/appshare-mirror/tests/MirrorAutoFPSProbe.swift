import Foundation

// Offline probe for the Auto FPS signal on the kind 9 viewport and the kind
// 216 initial screen selection (no view, socket or user data):
//   swiftc apps/mobile/modules/appshare-mirror/ios/MirrorTransport.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorControlConsent.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorPicturePolicy.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorGeometry.swift \
//     apps/mobile/modules/appshare-mirror/tests/MirrorAutoFPSProbe.swift \
//     -o /tmp/MirrorAutoFPSProbe && /tmp/MirrorAutoFPSProbe
//
// The wire rule: Auto travels as `autoFPS: true`, a manual cap and an unread
// preference travel as no `autoFPS` at all. The numeric `fps` stays the
// display maximum under Auto and the chosen ceiling under a manual cap, so
// Auto to manual at the same number is a different message and is still sent.
//
// The view and module are UIKit/ExpoModulesCore types and cannot be
// instantiated by an offline swiftc probe, so their exact wiring is audited
// in the source at the end.

@main
private struct MirrorAutoFPSProbe {
  private static let pane = MirrorGeometry.Size(width: 400, height: 800)
  private static let generation = "0123456789abcdef0123456789abcdef"

  static func main() {
    autoIsTrueAndKeepsTheDisplayRate()
    manualOmitsTheSignalAndKeepsItsCeiling()
    unknownSendsNoAutoSignal()
    autoToManualWithTheSameRateIsANewMessage()
    theInitialSelectionCarriesTheSignal()
    theGeometryAndResolutionFieldsDoNotChange()
    theViewPropagatesTheSignal()
    print("MIRROR AUTO FPS PROBE: wire, equality, initial selection and view wiring passed")
  }

  // MARK: - Kind 9 viewport

  private static func autoIsTrueAndKeepsTheDisplayRate() {
    let auto = mirrorViewportMessage(pane: pane, localCursor: true, fps: 120, autoFPS: true)!
    let fields = json(auto)
    expect(fields["autoFPS"] as? Bool == true, "Auto must say true on the wire")
    expect(fields["fps"] as? Int == 120, "Auto keeps the display's numeric rate")
  }

  private static func manualOmitsTheSignalAndKeepsItsCeiling() {
    let manual = mirrorViewportMessage(pane: pane, localCursor: true, fps: 60)!
    let fields = json(manual)
    expect(fields["autoFPS"] == nil, "a manual cap must omit autoFPS")
    expect(fields["fps"] as? Int == 60, "a manual cap keeps its numeric ceiling")
    let explicitFalse = mirrorViewportMessage(
      pane: pane, localCursor: true, fps: 60, autoFPS: false)!
    expect(json(explicitFalse)["autoFPS"] == nil, "an explicit false must also be omitted")
  }

  private static func unknownSendsNoAutoSignal() {
    let unknown = mirrorViewportMessage(pane: pane, localCursor: true, fps: 120)!
    expect(json(unknown)["autoFPS"] == nil, "an unread preference must not claim Auto")
  }

  private static func autoToManualWithTheSameRateIsANewMessage() {
    let auto = mirrorViewportMessage(pane: pane, localCursor: true, fps: 60, autoFPS: true)!
    let manual = mirrorViewportMessage(pane: pane, localCursor: true, fps: 60)!
    expect(auto != manual, "Auto to manual at the same rate must still be sent")
  }

  // MARK: - Kind 216 initial screen selection

  private static func theInitialSelectionCarriesTheSignal() {
    let auto = MirrorViewerModeRequest(
      generation: generation, mode: "mirror", fps: 120, autoFPS: true)
    let manual = MirrorViewerModeRequest(generation: generation, mode: "mirror", fps: 60)
    expect(json(auto)["autoFPS"] as? Bool == true, "the initial selection must carry Auto")
    expect(json(manual)["autoFPS"] == nil, "a manual initial selection omits autoFPS")
    let sameRateManual = MirrorViewerModeRequest(
      generation: generation, mode: "mirror", fps: 120)
    expect(auto != sameRateManual, "the initial selection must resend on Auto to manual")
  }

  // MARK: - Unchanged fields

  private static func theGeometryAndResolutionFieldsDoNotChange() {
    let squeezed = mirrorViewportMessage(
      pane: MirrorGeometry.Size(width: 0.5, height: 20_000), localCursor: true, fps: 60,
      autoFPS: true)!
    expect(squeezed.width == 1 && squeezed.height == 16384, "the pane clamp must not change")
    let sized = mirrorViewportMessage(
      pane: pane, localCursor: true, fps: 60, maxStreamLongEdge: 1920, autoFPS: true)!
    expect(sized.maxStreamLongEdge == 1920, "the resolution choice must not change")
    let odd = mirrorViewportMessage(
      pane: pane, localCursor: true, fps: 60, maxStreamLongEdge: 999, autoFPS: true)!
    expect(odd.maxStreamLongEdge == nil, "an unoffered resolution still travels as none")
    let clamped = mirrorViewportMessage(
      pane: pane, localCursor: true, fps: 240, autoFPS: true)!
    expect(clamped.fps == 120, "the numeric rate keeps its 24...120 clamp")
  }

  // MARK: - The view's wiring (source audit)

  private static func theViewPropagatesTheSignal() {
    let view = source("ios/AppShareMirrorView.swift")
    expect(
      view.contains("var maxFrameRate: Int?"),
      "the prop must distinguish an unknown preference from Auto")
    expect(
      view.contains("autoFPS: autoFPS"),
      "the pane change must carry the Auto signal")
    let auto = memberBody(view, "private var autoFPS: Bool?")
    expect(
      auto.contains("guard let maxFrameRate else { return nil }"),
      "an unknown preference must send nothing")
    expect(
      auto.contains("maxFrameRate <= 0 ? true : nil"),
      "only Auto may say true; a manual cap must be omitted")
    let fps = memberBody(view, "private var preferredFPS: Int")
    expect(
      fps.contains("min(displayMaximum, maxFrameRate)"),
      "a manual cap must stay the numeric ceiling")
    expect(
      fps.contains("guard let maxFrameRate, maxFrameRate > 0 else { return displayMaximum }"),
      "Auto and unknown must keep the display maximum")

    let module = source("ios/AppShareMirrorModule.swift")
    expect(
      !module.contains("view.maxFrameRate = value ?? 0"),
      "the prop must not turn an absent value into Auto")
    expect(
      module.contains("view.maxFrameRate = value\n"),
      "the prop must pass the value through, absence included")

    let session = source("ios/MirrorSession.swift")
    expect(
      session.contains("request.autoFPS = desiredViewport?.autoFPS"),
      "the initial selection must take the viewport's Auto signal")
    expect(
      session.contains("autoFPS: autoFPS"),
      "paneDidChange must hand the Auto signal to the wire composer")
  }

  // MARK: - Helpers

  private static func json<T: Encodable>(_ value: T) -> [String: Any] {
    guard
      let data = try? JSONEncoder().encode(value),
      let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else {
      preconditionFailure("cannot encode \(T.self)")
    }
    return fields
  }

  private static func expect(_ condition: Bool, _ message: String) {
    precondition(condition, message)
  }

  private static func moduleRoot() -> URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent() // tests
      .deletingLastPathComponent() // appshare-mirror
  }

  private static func source(_ relative: String) -> String {
    let url = moduleRoot().appendingPathComponent(relative)
    guard let text = try? String(contentsOf: url, encoding: .utf8) else {
      preconditionFailure("cannot read \(url.path)")
    }
    return text
  }

  /// The text from `signature` to the next member declaration.
  private static func memberBody(_ source: String, _ signature: String) -> String {
    guard let start = source.range(of: signature) else {
      preconditionFailure("missing declaration: \(signature)")
    }
    let rest = source[start.upperBound...]
    let next = ["\n  private func ", "\n  func ", "\n  private var ", "\n  private let ",
                "\n  private static func "]
      .compactMap { rest.range(of: $0)?.lowerBound }.min() ?? rest.endIndex
    return String(rest[..<next])
  }
}
