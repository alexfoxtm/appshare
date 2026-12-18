// CaptureGeometryPolicy (Sources/SillHost/CaptureGeometryPolicy.swift): generations, buffers and
// stale input for a changing capture canvas (issue #340).
//
//   swiftc -O Sources/StreamProtocol/CaptureGeometry.swift Sources/SillHost/CaptureGeometryPolicy.swift \
//       Tests/checks/capture-geometry/main.swift -o .build/checks/capture-geometry/check && .build/checks/capture-geometry/check
import Foundation

var failures = 0
var cases = 0
func check(_ ok: Bool, _ what: String) {
    cases += 1
    print((ok ? "ok   " : "FAIL ") + what)
    if !ok { failures += 1 }
}

typealias P = CaptureGeometryPolicy
let shared = CGRect(x: 100, y: 100, width: 800, height: 600)
let canvas = CGRect(x: 80, y: 80, width: 960, height: 720)
let menu = CaptureGeometry.Companion(kind: .popup, rect: .init(x: 820, y: 120, width: 180, height: 90))

// MARK: Generations

var life = P.Lifeline()
let first = life.next(canvas: canvas, shared: CGRect(x: 20, y: 20, width: 800, height: 600),
                      companions: [], pixelWidth: 1600, pixelHeight: 1200)
check(first?.generation == 1, "the first mapping is generation 1")
let same = life.next(canvas: canvas, shared: CGRect(x: 20, y: 20, width: 800, height: 600),
                     companions: [], pixelWidth: 1600, pixelHeight: 1200)
check(same?.generation == 1, "an unchanged mapping keeps its generation")
let grew = life.next(canvas: canvas.union(menu.rect.cgRect), shared: CGRect(x: 20, y: 20, width: 800, height: 600),
                     companions: [menu], pixelWidth: 1600, pixelHeight: 1200)
check(grew?.generation == 2, "a menu starts a generation")
let moved = life.next(canvas: canvas.union(menu.rect.cgRect), shared: CGRect(x: 24, y: 20, width: 800, height: 600),
                      companions: [menu], pixelWidth: 1600, pixelHeight: 1200)
check(moved?.generation == 3, "a window move at the same size starts a generation")
let resized = life.next(canvas: canvas.union(menu.rect.cgRect), shared: CGRect(x: 24, y: 20, width: 800, height: 600),
                        companions: [menu], pixelWidth: 960, pixelHeight: 720)
check(resized?.generation == 4, "a new encoded size starts a generation")
check(life.next(canvas: .zero, shared: shared, companions: [], pixelWidth: 0, pixelHeight: 0) == nil,
      "an empty mapping is not a stamp")
check(life.generation == 4, "and it does not spend a generation")
check(life.current?.message.generation == 4 && life.current?.message.companions == [menu],
      "the current stamp carries the companions")

// MARK: Buffers

var gate = P.BufferGate()
check(gate.admits(pixelWidth: 400, pixelHeight: 300, source: 7), "before a change every buffer is admitted")
gate.begin(generation: 9, pixelWidth: 960, pixelHeight: 720, source: 10, cut: 100)
check(gate.awaitsFirstBuffer, "a new mapping waits for its first buffer")
check(!gate.admits(pixelWidth: 800, pixelHeight: 600, source: 7, displayTime: 90), "an old buffer is never labelled with the new mapping")
check(!gate.admits(pixelWidth: 960, pixelHeight: 720, source: 7, displayTime: 101), "another source's buffer is dropped too")
check(!gate.admits(pixelWidth: 800, pixelHeight: 600, source: 10, displayTime: 101), "the old size is still dropped")
check(!gate.admits(pixelWidth: 960, pixelHeight: 720, source: 10, displayTime: 100), "a buffer displayed at the cut is the old picture")
check(!gate.admits(pixelWidth: 960, pixelHeight: 720, source: 10), "a buffer with no display time proves nothing")
check(gate.admits(pixelWidth: 960, pixelHeight: 720, source: 10, displayTime: 101), "the first buffer after the cut is admitted")
check(!gate.awaitsFirstBuffer, "and the wait ends")
check(gate.admits(pixelWidth: 960, pixelHeight: 720, source: 10, displayTime: 102), "later buffers of it are admitted")

var remap = P.BufferGate()
remap.begin(generation: 3, pixelWidth: 960, pixelHeight: 720, source: 0, cut: 200)
check(!remap.admits(pixelWidth: 960, pixelHeight: 720, source: 0, displayTime: 150),
      "a same-size remap drops a buffer from before the cut")
check(remap.admits(pixelWidth: 960, pixelHeight: 720, source: 0, displayTime: 201),
      "and admits the first one after it")

// MARK: Input

check(P.admitsInput(generation: 3, current: 4, isRelease: false) == false, "a press from an older generation is dropped")
check(P.admitsInput(generation: 3, current: 4, isRelease: true), "a release from an older generation is delivered")
check(P.admitsInput(generation: 4, current: 4, isRelease: false), "a press from the current generation is delivered")
check(P.admitsInput(generation: nil, current: 4, isRelease: false), "an unstamped press (an older device) is delivered")

let point = P.point(CGPoint(x: 0.5, y: 0.25), in: canvas)
check(point == CGPoint(x: 80 + 480, y: 80 + 180), "a fraction maps onto the canvas")
check(P.fraction(of: point, in: canvas) == CGPoint(x: 0.5, y: 0.25), "and back")
check(P.fraction(of: CGPoint(x: 10, y: 10), in: .zero) == .zero, "a degenerate canvas maps nothing")

// MARK: The kind 8 stamp

let payload = Data(#"{"pointer":{"_0":"leftDown"},"x":0.5,"y":0.25}"#.utf8)
let stamped = P.stamp(7, into: payload)
check(P.generation(from: stamped) == 7, "the stamp reads back")
let object = (try? JSONSerialization.jsonObject(with: stamped)) as? [String: Any]
check(object?["x"] as? Double == 0.5 && object?["y"] as? Double == 0.25,
      "the device's own fields are kept")
check(P.generation(from: payload) == nil, "a payload without a stamp reads none")
check(P.stamp(7, into: Data("not json".utf8)) == Data("not json".utf8), "a payload that is not JSON is unchanged")
check(P.generation(from: Data(#"{"geometry":-1}"#.utf8)) == nil, "a negative stamp is none")
check(P.generation(from: Data(#"{"geometry":4294967296}"#.utf8)) == nil, "a stamp past UInt32 is none")

print(failures == 0 ? "all \(cases) cases passed" : "\(failures) of \(cases) cases failed")
exit(failures == 0 ? 0 : 1)
