"""One-line mutants of ScopedRevealScroll.swift; each must make the scoped-reveal-scroll check fail."""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import module
F = "Sources/SillHost/ScopedRevealScroll.swift"
module.mutate("scoped-reveal-scroll", [
    ("hidden 1x1 text is a sliver", F, "frame.width > 1, frame.height >= 0,", "frame.width >= 1, frame.height >= 0,"),
    ("slivers on either side", F, "return upward ? frame.minY <= anchorY : frame.minY >= anchorY", "return true"),
    ("a frame taller than the view", F, "guard frame.height <= visible.height * 0.9 else { return false }", ""),
    ("visible frames count", F, "return upward ? frame.maxY <= visible.minY + 0.5 : frame.minY >= visible.maxY - 0.5", "return true"),
    ("farthest instead of nearest", F, "let order = upward ? Array((0..<anchor).reversed()) : Array((anchor + 1)..<nodes.count)", "let order = upward ? Array(0..<anchor) : Array(((anchor + 1)..<nodes.count).reversed())"),
    ("containers are targets", F, "nodes[i].leaf && !excluded(i) && offscreen", "!excluded(i) && offscreen"),
    ("dead ones not skipped", F, "nodes[i].leaf && !excluded(i) && offscreen", "nodes[i].leaf && offscreen"),
    ("no region fallback", F, "return upward ? nodes.indices.last(where: usable) : nodes.indices.first(where: usable)", "return nil"),
    ("container anchor accepted in reverse order", F, "guard upward ? target < anchor : anchor < target else { return nil }", "guard target != anchor else { return nil }"),
    ("clippable edge measured", F, "return upward ? new.minY - old.minY : new.maxY - old.maxY", "return new.minY - old.minY"),
    ("slivers measured", F, "guard let new, new.height > 1,", "guard let new,"),
    ("no threshold", F, "&& pending >= threshold", ""),
    ("no interval", F, "&& now - last >= RevealScroll.interval", ""),
    ("not one at a time", F, "!awaiting && !ended && direction", "!ended && direction"),
    ("no credit", F, "credit += moved - pending", "credit += 0"),
    ("reversal keeps the owed", F, "                pending = 0\n                credit = 0\n                dead = 0", "                credit = 0\n                dead = 0"),
    ("never ends", F, "if dead >= RevealScroll.maxDead { end() }", ""),
    ("wrong way counts as moved", F, "let moved = (shift ?? 0) * direction", "let moved = abs(shift ?? 0)"),
    ("ends both ways", F, "if direction > 0 { endedUp = true } else if direction < 0 { endedDown = true }", "endedUp = true; endedDown = true"),
], sys.argv[1])
