// A Mirror viewer's requested limits (its viewport's fps and maxStreamLongEdge) and the picture
// the Mac encoder actually runs: MirrorStreamLimits' output (compiled, with StreamRate), and the
// wiring that carries a request to the running session, read as text (HEVCEncoder, StreamServer,
// StreamCoordinator).
//
//   Tests/checks/mirror-stream-limits/run.sh
//   Tests/checks/mirror-stream-limits/run.sh --mutants
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print("\(ok ? "ok" : "FAIL") \(what)")
    if !ok { failures += 1 }
}
func eq<T: Equatable>(_ a: T, _ b: T, _ what: String) {
    check(a == b, "\(what): \(a)" + (a == b ? "" : " (want \(b))"))
}
func close(_ a: Double, _ b: Double, _ what: String) {
    check(abs(a - b) < 1e-9, "\(what): \(a)" + (abs(a - b) < 1e-9 ? "" : " (want \(b))"))
}

// MARK: The requested caps made effective (MirrorStreamLimits.output)

func out(_ width: Int, _ height: Int, base: Int = 60, software: Bool = false,
         edge: Int? = nil, fps: Int = 0) -> MirrorStreamLimits.Output {
    MirrorStreamLimits.output(width: width, height: height, baseFPS: base, software: software,
                              maxLongEdge: edge, fps: fps)
}

// The same 120 asked of one display, at two pixel limits: the full picture only fits 60, its
// 1080p output fits 120. The rate follows the output's size, not the source's.
let full4K = out(3840, 2160, edge: nil, fps: 120)
let hd4K = out(3840, 2160, edge: 1920, fps: 120)
eq(full4K.fps, 60, "a 4K picture asked at 120 runs at the StreamRate ceiling, 60")
eq(hd4K.fps, 120, "its 1080p output, asked at 120, keeps 120")
eq(full4K.width, 3840, "no limit is the source's width")
eq(hd4K.width, 1920, "a 1920 limit is the long side, exactly")
eq(hd4K.height, 1080, "and the shape follows: 3840×2160 to 1920×1080")
close(hd4K.bitrateScale, 0.5, "1080p at 120 keeps half the 4K60 pixel rate")
close(full4K.bitrateScale, 1.0, "no change is the whole knob")
eq(out(3840, 2160, edge: 1920, fps: 60).fps, 60, "1080p asked at 60 runs at 60")
close(out(3840, 2160, edge: 1920, fps: 60).bitrateScale, 0.25, "1080p60 is a quarter of the pixels")

// A limit larger than the source never upscales it, and 0 or a negative edge is no limit.
let small = out(1280, 720, edge: 3840, fps: 60)
eq(small.width, 1280, "a limit over the source leaves its width")
eq(small.height, 720, "and its height")
eq(small.fps, 60, "and its rate fits it")
check(out(1280, 720, edge: 0, fps: 60) == small, "edge 0 is no limit")
check(out(1280, 720, edge: -1920, fps: 60) == small, "a negative edge is no limit")
check(out(1280, 720, edge: nil, fps: 60) == small, "nil is no limit")
let uncappedOdd = out(3023, 1963, edge: nil, fps: 60)
check(uncappedOdd.width == 3023 && uncappedOdd.height == 1963,
      "with no limit an odd source is not rounded: the encoder was made at that size")

// Odd sources: a capped side rounds down to even, the long side stays at the limit's even side,
// and the shorter one never reaches 0.
let odd = out(3023, 1963, edge: 1280, fps: 120)
eq(odd.width % 2, 0, "a capped width is even")
eq(odd.height % 2, 0, "a capped height is even")
check(odd.width <= 1280 && odd.height <= 1280 && max(odd.width, odd.height) == 1280,
      "the long side is the limit, nothing over it")
check(abs(Double(odd.width) / Double(odd.height) - 3023.0 / 1963.0) < 0.01, "the shape is kept")
let tiny = out(1, 10_000, edge: 2, fps: 60)
eq(tiny.width, 2, "a capped side is at least 2 pixels wide")
eq(tiny.height, 2, "on both sides")
eq(out(1000, 4000, edge: 1000, fps: 60).height, 1000, "the long side is a capped portrait's height")

// The rate: a viewer that said nothing keeps the encoder's own rate; the floor never raises a
// lower request; a rate over the budget steps down through StreamRate's ladder.
eq(out(3840, 2160, base: 60, fps: 0).fps, 60, "no viewer rate is the running rate")
eq(out(7680, 4320, fps: 24).fps, 24, "8K asked at 24 stays 24, under the floor")
eq(out(7680, 4320, fps: 30).fps, 30, "8K asked at 30 keeps 30")
eq(out(7680, 4320, fps: 120).fps, 30, "8K asked at 120 gets the ladder's last, 30")
eq(out(2600, 2000, fps: 100).fps, 100, "exactly at the budget keeps the asked rate")
eq(out(2601, 2000, fps: 100).fps, 90, "one pixel over steps down to 90")

// The software encoder has no hardware budget here (its own cap is its caller's).
eq(out(3840, 2160, software: true, fps: 120).fps, 120, "software: the asked rate, not the hardware ladder")

// A property pass over sizes, limits and rates: never upscaled, never above what was asked,
// always the StreamRate answer at the picture it really runs, always a positive share.
var propertyFailures = 0
for width in [640, 1280, 1920, 3024, 3840, 6016] {
    for height in [360, 720, 1080, 1964, 2160, 3384] {
        for edge in [nil, 1280, 1920, 2560, 3840] as [Int?] {
            for fps in [24, 30, 60, 90, 120] {
                let o = out(width, height, base: 60, edge: edge, fps: fps)
                let sourceEdge = max(width, height)
                let wantEdge = min(edge ?? sourceEdge, sourceEdge)
                if o.width > width || o.height > height { propertyFailures += 1 }
                if max(o.width, o.height) > wantEdge { propertyFailures += 1 }
                if o.fps > fps { propertyFailures += 1 }
                if StreamRate.capped(o.fps, pixels: o.width * o.height, software: false) != o.fps {
                    propertyFailures += 1
                }
                if !(o.bitrateScale > 0) { propertyFailures += 1 }
            }
        }
    }
}
eq(propertyFailures, 0, "property pass: upscaling, over-asking, re-capping and a zero share")

// MARK: The request reaching the Mac encoder (read as text)

let arguments = CommandLine.arguments
func path(_ flag: String, _ fallback: String) -> String {
    arguments.firstIndex(of: flag).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil } ?? fallback
}
func read(_ path: String) -> String {
    (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
}
func body(of source: String, from start: String, to end: String) -> String? {
    guard let a = source.range(of: start), let b = source.range(of: end, range: a.upperBound..<source.endIndex) else { return nil }
    return String(source[a.upperBound..<b.lowerBound])
}
func ordered(_ text: String?, _ parts: [String]) -> Bool {
    guard let text else { return false }
    var from = text.startIndex
    for part in parts {
        guard let hit = text.range(of: part, range: from..<text.endIndex) else { return false }
        from = hit.upperBound
    }
    return true
}

// The viewer's edge is one of the menu's, its rate 24 to 120, and both go to the coordinator.
let server = read(path("--server-mutant", "Sources/SillHost/StreamServer.swift"))
check(!server.isEmpty, "the server source is readable")
check(server.contains("[1280, 1920, 2560, 3840].contains(edge)"), "the server takes only the menu's edges")
check(server.contains("let fps = viewport.fps, (24...120).contains(fps)"), "the server holds the rate to 24...120")
check(server.contains("onMirrorLimits?(client.connection, generation, viewport.maxStreamLongEdge, fps)"),
      "the viewer's requested edge and rate reach the coordinator")

// The coordinator caps the requested rate by the running ceiling and hands both to the encoder
// that owns this viewer's picture.
let coordinator = read(path("--coordinator-mutant", "Sources/SillHost/StreamCoordinator.swift"))
check(!coordinator.isEmpty, "the coordinator source is readable")
let limits = body(of: coordinator, from: "server.onMirrorLimits = {", to: "server.onIndependentMirrorKeyframeNeeded")
check(ordered(limits, ["let rate = min(requested, self.mirrorCaptureCeiling)",
                       "viewer.pipeline.setLimits(edge: edge, fps: rate)",
                       "self.encoder?.setMirrorLimits(maxLongEdge: edge, fps: rate)"]),
      "the coordinator caps the request and hands the edge and rate to the viewer's encoder")
check(coordinator.contains("private var mirrorCaptureCeiling: Int { useSoftwareEncoder ? min(60, maxFPS) : maxFPS }"),
      "the ceiling is the Mac's rate, and 60 on the software encoder")

// The encoder keeps the request apart from the running picture: it computes from the source's
// size, stores the request, and only a frame's hand-over to a new session makes it active.
let encoder = read(path("--encoder-mutant", "Sources/SillHost/HEVCEncoder.swift"))
check(!encoder.isEmpty, "the encoder source is readable")
check(encoder.contains("MirrorStreamLimits.output(width: width, height: height, baseFPS: self.fps"),
      "a new request is computed from the source's size and the running base rate")
check(encoder.contains("self.requestedOutput = output"), "a request is stored as the requested output")
check(!encoder.contains("self.activeOutput = output"), "a request never becomes the running output at once")
check(encoder.contains("let interval = 1 / Double(activeOutput.fps)"),
      "the capture cadence follows the running picture's rate, not the requested one")
let handOver = body(of: encoder, from: "if handOver != nil, let next = replacement {", to: "let needsUsableKeyframe")
check(ordered(handOver, ["activeOutput = requestedOutput",
                         "nextCaptureAt = now + 1 / Double(activeOutput.fps)"]),
      "the requested picture becomes active only when the replacement session takes a frame")
let replacement = body(of: encoder, from: "private func makeReplacement() {", to: "/// A session holding no frame")
check(ordered(replacement, ["let output = requestedOutput",
                            "let scaled = output.width != width || output.height != height",
                            "HEVCEncoder.makeSession(width: output.width, height: output.height, fps: output.fps"]),
      "the replacement session is made at the requested picture, scaled only when it differs from the source")

print(failures == 0 ? "mirror-stream-limits: all passed" : "mirror-stream-limits: \(failures) FAILED")
exit(failures == 0 ? 0 : 1)
