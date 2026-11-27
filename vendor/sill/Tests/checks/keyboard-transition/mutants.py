"""Check that each deliberate change to the production transition or mapping fails its timeline."""
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import module

F = "iOSClient/StreamFit.swift"
mutants = [
    ("ignore rotation with the keyboard up", F, "if self.pane != pane {", "if self.pane?.inset != pane.inset {"),
    ("wait again on rapid reversal", F, ", !Self.matchesFit(frame, pane.requestedFit)", ""),
    ("compare encoded pixels to requested points", F,
     "return abs(frame.height - frame.width * ratio) <= 2 * max(1, ratio)", "return frame == fit"),
    ("require the exact aspect even with encoder rounding", F,
     "return abs(frame.height - frame.width * ratio) <= 2 * max(1, ratio)", "return frame.height == frame.width * ratio"),
    ("allow only one pixel per side even at a fractional capture scale", F,
     "<= 2 * max(1, ratio)", "<= 1 + ratio"),
    ("time out early", F, "static let timeout: Double = 1", "static let timeout: Double = 0.5"),
    ("never time out", F, " || deadline.map({ now >= $0 }) == true", ""),
    ("restart the timeout when an old frame repeats", F, "let wasAwaiting = deadline != nil",
     "let wasAwaiting = deadline != nil\n            if wasAwaiting { deadline = now + Self.timeout }"),
    ("a missing picture acknowledges the refit", F,
     "frame.width > 0 && frame.height > 0 && frame != $0", "frame != $0"),
    ("wait for an exact fit even when Mac supplies a different size", F,
     "frame.width > 0 && frame.height > 0 && frame != $0", "frame != $0 && Self.matchesFit(frame, pane.requestedFit)"),
    ("allow new clicks during the wait", F, "var acceptsNewPointer: Bool { deadline == nil }",
     "var acceptsNewPointer: Bool { true }"),
    ("shrink the old picture to the visible pane", F,
     "let full = StreamFit.videoRect(in: CGRect(origin: .zero, size: pane.size), videoSize: frame)",
     "let full = StreamFit.videoRect(in: pane.visibleBounds, videoSize: frame)"),
    ("centre a short old frame vertically on hide", F,
     "return CGRect(x: full.minX, y: 0, width: full.width, height: full.height)", "return full"),
    ("anchor the old picture at the left edge", F, "return CGRect(x: full.minX, y: 0,",
     "return CGRect(x: 0, y: 0,"),
    ("continue to use the full pane after settle", F,
     "return StreamFit.videoRect(in: pane.visibleBounds, videoSize: frame)",
     "return StreamFit.videoRect(in: CGRect(origin: .zero, size: pane.size), videoSize: frame)"),
    ("pan against the full pane behind the keyboard", F, "var zoomSize: CGSize { visibleBounds.size }",
     "var zoomSize: CGSize { size }"),
    ("wait again for a window that already timed out", F, " && frame != unanswered", ""),
    ("snap the timeout to its target", F, "return wasAwaiting || newFrame", "return newFrame"),
    ("snap a late frame to its target", F, "return wasAwaiting || newFrame", "return wasAwaiting"),
    ("jump to the destination origin before animating", F, "x: previous.minX, y: previous.minY", "x: next.minX, y: next.minY"),
    ("stretch the picture during the animation", F,
     "height: previous.width * next.height / next.width", "height: previous.height"),
    ("map touch against the pane origin", F,
     "let x = (point.x - rect.minX) / rect.width", "let x = point.x / rect.width"),
    ("a floating keyboard starts a transition", F,
     "isDocked(keyboard, under: pane) else { return 0 }", "keyboard.height > 0 else { return 0 }"),
]
sys.exit(0 if module.mutate("keyboard-transition", mutants, sys.argv[1]) else 1)
