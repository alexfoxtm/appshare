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

if failures == 0 { print("capture-start-watch: every case passed") } else { print("capture-start-watch: \(failures) failed"); exit(1) }
