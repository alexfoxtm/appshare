// Pure check of CaptureStartWatch with a fake clock (run.sh compiles it with CaptureStartWatch.swift).
import Foundation
var failures = 0
func expect(_ ok: Bool, _ what: String, line: Int = #line) {
    if !ok { failures += 1; print("FAIL (line \(line)): \(what)") }
}

// The rule's own numbers and words.
expect(CaptureStartWatch.limit == 8, "the start's limit is 8 s")
expect(CaptureStartWatch(beganAt: 0).limit == CaptureStartWatch.limit, "the default limit is the rule's")
expect(CaptureStartWatch.failureNote == "Screen capture didn’t start. Restart this Mac if it keeps happening.",
       "the failure's plain words")

// A fresh start waits, and is not a stall before its limit.
var watch = CaptureStartWatch(beganAt: 100)
expect(watch.phase == .waiting, "a start begins waiting")
expect(watch.deadline == 108, "the deadline is the start plus the limit")
expect(!watch.stalled(at: 100), "not stalled at the start")
expect(!watch.stalled(at: 107.999), "not stalled just before the limit")

// ScreenCaptureKit's answer alone is not a picture.
watch.startAnswered(at: 101)
expect(watch.phase == .running, "an answer while in time is running")
expect(!watch.stalled(at: 107.999), "an answered start is still not a stall before its limit")

// A first frame in time ends the start; later silence is a static screen, never a stall.
expect(watch.frame(at: 102), "a first frame in time is shown")
expect(watch.phase == .live, "a first frame makes the start live")
expect(!watch.stalled(at: 1_000_000), "a live start is never a stall, however still the screen")
expect(watch.frame(at: 1_000_001), "frames after a good start still pass")
// A late answer cannot reopen or close a live start.
watch.startAnswered(at: 1_000_002)
expect(watch.phase == .live, "a start's answer after a frame changes nothing")

// The boundary: a frame exactly at the deadline is late and is never shown, even if more come.
var late = CaptureStartWatch(beganAt: 0)
expect(!late.frame(at: 8), "a frame at the deadline is late")
expect(late.phase == .stalled, "a late frame stalls the start")
expect(!late.frame(at: 7), "a later frame does not reopen a stalled start")
expect(!late.frame(at: 9), "no frame of a stalled start is shown")
expect(late.stalled(at: 0), "a stalled start stays stalled")

// An answer at or after the deadline is a stall too.
var answeredLate = CaptureStartWatch(beganAt: 0)
answeredLate.startAnswered(at: 8)
expect(answeredLate.phase == .stalled, "an answer at the deadline is a stall")
expect(!answeredLate.frame(at: 8.1), "a frame after a late answer is not shown")

// No answer and no frame: the limit is the failure.
let silent = CaptureStartWatch(beganAt: 10)
expect(!silent.stalled(at: 17.999) && silent.stalled(at: 18), "silence stalls at the limit")

// A clock that went back is not elapsed time, and a negative limit never stalls before the start.
var back = CaptureStartWatch(beganAt: 100)
expect(!back.stalled(at: 99), "a clock before the start is not a stall")
var negative = CaptureStartWatch(beganAt: 100, limit: -5)
expect(!negative.stalled(at: 99), "a negative limit does not stall before the start")
expect(negative.stalled(at: 100), "a negative limit stalls at the start")

// A caller's own limit is used.
var tight = CaptureStartWatch(beganAt: 10, limit: 0.5)
expect(!tight.stalled(at: 10.49) && tight.stalled(at: 10.5), "a short limit stalls at its own deadline")

// A frame in time needs no answer: ScreenCaptureKit delivering a picture is its own answer.
var frameFirst = CaptureStartWatch(beganAt: 0)
expect(frameFirst.frame(at: 1) && frameFirst.phase == .live, "a frame in time before the answer is shown and ends the start")

// MARK: The wiring, read as text

// The rule above is only half of it: WindowCapture must run this watch, drop a late frame, and
// answer a stall without waiting for its stop, each stop held to its own stream's kind; the
// coordinator must record a failed start in its own field, with the right words for the window
// and the second viewer. This check compiles no ScreenCaptureKit and no coordinator, so it reads
// them; CAPTURE_ROOT points the reads at a copy for the mutants.
let root = ProcessInfo.processInfo.environment["CAPTURE_ROOT"] ?? "."
func source(_ path: String) -> String {
    guard let text = try? String(contentsOfFile: root + "/" + path, encoding: .utf8) else {
        fatalError("cannot read \(path)")
    }
    return text
}
func slice(_ text: String, from start: String, to end: String) -> Substring {
    guard let a = text.range(of: start), let b = text.range(of: end, range: a.upperBound..<text.endIndex) else {
        fatalError("missing \(start) … \(end)")
    }
    return text[a.upperBound..<b.lowerBound]
}
func occurrences(_ text: String, of needle: String) -> Int { text.components(separatedBy: needle).count - 1 }

let capture = source("Sources/SillHost/WindowCapture.swift")
let coordinator = source("Sources/SillHost/StreamCoordinator.swift")

// The start's own body, up to the first-frame wait it ends with.
let start = slice(capture, from: "func start(filter:", to: "/// Waits, without blocking")
// A7: the bound begins after the predecessor's stop, which is itself bounded.
if let stop = start.range(of: "await halt(previous"), let deadline = start.range(of: "let deadline = ContinuousClock.now"),
   let began = start.range(of: "let began = ProcessInfo") {
    expect(stop.lowerBound < deadline.lowerBound && stop.lowerBound < began.lowerBound,
           "the start's bound is made after the predecessor's stop")
} else {
    expect(false, "the predecessor's stop, the deadline and the begin time are all in the start")
}
// A2: a stall is answered at once; its stop runs on its own.
let stall = slice(String(start), from: "if error is CaptureStartStalled {", to: "} else if !(error is ScopedCaptureWait.TimedOut) {")
expect(stall.contains("Task.detached"), "a stalled start's stop runs detached")
expect(!stall.contains("await halt("), "a stalled start does not wait for its stop")
// The rule is the sample handler's and the first-frame wait's, not just a value: a frame at or
// after the bound is dropped, one in time ends the watch, and the wait fails as a stall.
let firstFrame = slice(capture, from: "private func awaitFirstFrame(", to: "/// The stream a bounded setup made")
expect(firstFrame.contains("startWatch?.stalled(at: now)") && firstFrame.contains("throw CaptureStartStalled(limit: CaptureStartWatch.limit)"),
       "the first-frame wait reads the watch and throws the stall")
expect(capture.contains("if var watch = startWatch {")
       && capture.contains("guard watch.frame(at: ProcessInfo.processInfo.systemUptime) else {"),
       "the sample handler judges a frame by the start's watch")
// A6: a stop is held to the kind of the stream it stops. Only the predecessor's stop reads the
// slot's old kind; this start's own stream is stopped by this start's own setting.
expect(start.contains("halt(previous, scoped: taken.scoped)") && !start.contains("let scoped = taken.scoped"),
       "the predecessor's stop reads the predecessor's kind, and it is not reused")
expect(occurrences(String(start), of: "halt(stream, scoped: scopedUnavailable != nil)") == 2,
       "this start's stream is stopped with this start's kind (a stall's stop and a lost stream)")
expect(start.contains("(scopedUnavailable == nil && self.stream !== stream)"),
       "a lost stream is not judged by the predecessor's kind")

// F3: the setup runs inside the bounded wait itself, on the global queue it begins on, never
// on the capture queue the frames arrive on.
expect(capture.contains("try await ScopedCaptureWait.run(until: deadline) { [weak self] done in"),
       "the capture setup runs directly in the bounded wait, not on the frame queue")

// F1/F5: the menu's line is recorded in one place, where a capture start throws, and only for a
// start that never answered: a window that gave no picture is about the window, not the Mac.
let pipelineStart = slice(coordinator, from: "started = try await capture.start(filter: filter",
                          to: "let streamReady = ProcessInfo.processInfo.systemUptime")
expect(pipelineStart.contains("if error is ScopedCaptureWait.TimedOut {")
       && pipelineStart.contains("status.update { $0.captureStartFailure = CaptureStartWatch.failureNote }")
       && !pipelineStart.contains("CaptureStartStalled"),
       "the one recording place takes only a start that never answered")
// F2: a picture that starts clears the line, and so does the last device leaving.
expect(occurrences(coordinator, of: "$0.captureStartFailure = nil") == 4,
       "a good pipeline start, both independent Mirror activations and the last device leaving clear the line")
expect(coordinator.contains("if $0.devices.isEmpty { $0.captureStartFailure = nil }"),
       "the last device leaving clears the line")
expect(!coordinator.contains("lastStageFailure = \"screen capture"),
       "a capture start failure is never the virtual display's")
// A3: the window path gives the restart words only to a start that never answered; one that
// answered without a picture points at the window.
expect(coordinator.contains("""
                if error is ScopedCaptureWait.TimedOut {
                    note(CaptureStartWatch.failureNote)
                } else if captureGate.verdict == .denied {
"""), "the window path's restart words are for a start that never answered")
// F4: the Mirror restart words need the display still there and awake; a sleeping display or
// one that changed keeps the old sentence.
expect(occurrences(coordinator, of: "CGDisplayIsAsleep(displayID) == 0") == 2,
       "both Mirror catches give the restart words only to a display that is there and awake")
// F2/A4: the second viewer's Mirror starts its own capture, so it records a never-answered start
// itself, and clears the line once its picture is up.
let independent = slice(coordinator, from: "} catch {\n                // This path starts its own capture, outside startPipeline",
                        to: "fail(\"independent capture\",")
expect(independent.contains("if error is ScopedCaptureWait.TimedOut {")
       && independent.contains("status.update { $0.captureStartFailure = CaptureStartWatch.failureNote }")
       && independent.contains("live() && CGDisplayIsAsleep(displayID) == 0"),
       "the second viewer's Mirror records a never-answered start, and keeps the old words unless the display is there and awake")

if failures == 0 { print("capture-start-watch: every case passed") } else { print("capture-start-watch: \(failures) failed"); exit(1) }
