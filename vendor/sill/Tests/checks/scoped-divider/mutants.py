"""Each mutant changes one behavior in its own copy of the check's sources (one folder per mutant
under .build/checks/scoped-divider/mutants/, never the file itself); the scoped-divider check must
fail on every one.
usage: mutants.py ROOT"""
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import module

CHECK = "scoped-divider"
ROOT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "..", ".."))
OUT = os.path.join(ROOT, ".build", "checks", CHECK, "mutants")

PROTOCOL = "Sources/StreamProtocol/ScopedDivider.swift"
STROKE = "Sources/SillHost/ScopedDividerStroke.swift"

MUTANTS = [
    # What a descriptor says and contains.
    ("a descriptor's token need not be lowercase", PROTOCOL,
     r"""        ScopedDividerDrag.isLowercaseUUID(token)
            && [x, y, width, height].allSatisfy(\.isFinite)""",
     r"""        !token.isEmpty
            && [x, y, width, height].allSatisfy(\.isFinite)"""),
    ("a descriptor may start above the window", PROTOCOL,
     r"""            && x >= 0 && y >= 0 && width > 0 && height > 0 && x + width <= 1 && y + height <= 1""",
     r"""            && x >= 0 && y >= -1 && width > 0 && height > 0 && x + width <= 1 && y + height <= 1"""),
    ("a descriptor past the right edge is valid", PROTOCOL,
     r"""            && x >= 0 && y >= 0 && width > 0 && height > 0 && x + width <= 1 && y + height <= 1""",
     r"""            && x >= 0 && y >= 0 && width > 0 && height > 0 && x + width <= 1.01 && y + height <= 1"""),
    ("a descriptor with no width is valid", PROTOCOL,
     r"""            && x >= 0 && y >= 0 && width > 0 && height > 0 && x + width <= 1 && y + height <= 1""",
     r"""            && x >= 0 && y >= 0 && width >= 0 && height > 0 && x + width <= 1 && y + height <= 1"""),
    ("a descriptor with no height is valid", PROTOCOL,
     r"""            && x >= 0 && y >= 0 && width > 0 && height > 0 && x + width <= 1 && y + height <= 1""",
     r"""            && x >= 0 && y >= 0 && width > 0 && height >= 0 && x + width <= 1 && y + height <= 1"""),
    ("a descriptor's left edge is excluded", PROTOCOL,
     r"""        px.isFinite && py.isFinite && px >= x && px < x + width && py >= y && py < y + height""",
     r"""        px.isFinite && py.isFinite && px > x && px < x + width && py >= y && py < y + height"""),
    ("a descriptor's right edge is included", PROTOCOL,
     r"""        px.isFinite && py.isFinite && px >= x && px < x + width && py >= y && py < y + height""",
     r"""        px.isFinite && py.isFinite && px >= x && px <= x + width && py >= y && py < y + height"""),
    ("a descriptor's top edge is excluded", PROTOCOL,
     r"""        px.isFinite && py.isFinite && px >= x && px < x + width && py >= y && py < y + height""",
     r"""        px.isFinite && py.isFinite && px >= x && px < x + width && py > y && py < y + height"""),
    ("a descriptor's bottom edge is included", PROTOCOL,
     r"""        px.isFinite && py.isFinite && px >= x && px < x + width && py >= y && py < y + height""",
     r"""        px.isFinite && py.isFinite && px >= x && px < x + width && py >= y && py <= y + height"""),
    ("a point above the rectangle is inside", PROTOCOL,
     r"""        px.isFinite && py.isFinite && px >= x && px < x + width && py >= y && py < y + height""",
     r"""        px.isFinite && py.isFinite && px >= x && px < x + width && py < y + height"""),

    # What a drag step says.
    ("a drag's token need not be lowercase", PROTOCOL,
     r"""        Self.isLowercaseUUID(token) && Self.isLowercaseUUID(stroke)""",
     r"""        Self.isLowercaseUUID(stroke)"""),
    ("a drag's stroke need not be lowercase", PROTOCOL,
     r"""        Self.isLowercaseUUID(token) && Self.isLowercaseUUID(stroke)""",
     r"""        Self.isLowercaseUUID(token)"""),
    ("a drag anchor may be x = 1", PROTOCOL,
     r"""            && x.isFinite && y.isFinite && (0..<1).contains(x) && (0..<1).contains(y)""",
     r"""            && x.isFinite && y.isFinite && (0...1).contains(x) && (0..<1).contains(y)"""),
    ("a drag anchor may be y = 1", PROTOCOL,
     r"""            && x.isFinite && y.isFinite && (0..<1).contains(x) && (0..<1).contains(y)""",
     r"""            && x.isFinite && y.isFinite && (0..<1).contains(x) && (0...1).contains(y)"""),
    ("a drag delta may exceed one window", PROTOCOL,
     r"""            && delta.isFinite && abs(delta) <= 1""",
     r"""            && delta.isFinite && abs(delta) <= 2"""),
    ("a drag delta of exactly one is refused", PROTOCOL,
     r"""            && delta.isFinite && abs(delta) <= 1""",
     r"""            && delta.isFinite && abs(delta) < 1"""),
    ("the begin phase label changes", PROTOCOL,
     r"""        case begin, move, end, cancel""",
     r"""        case begin = "start", move, end, cancel"""),
    ("a drag payload may be longer", PROTOCOL,
     r"""    public static let maxPayloadBytes = 512""",
     r"""    public static let maxPayloadBytes = 64"""),

    # What counts as a verified divider.
    ("a divider wider than 24 pt is verified", STROKE,
     r"""              g.window.contains(g.divider), g.divider.width > 0, Double(g.divider.width) <= maxWidth,""",
     r"""              g.window.contains(g.divider), g.divider.width > 0, true,"""),
    ("a divider shorter than two fifths of the window is verified", STROKE,
     r"""              Double(g.divider.height) >= minHeightShare * Double(g.window.height),""",
     r"""              true,"""),
    ("a divider outside the window is verified", STROKE,
     r"""              g.window.contains(g.divider), g.divider.width > 0, Double(g.divider.width) <= maxWidth,""",
     r"""              true, g.divider.width > 0, Double(g.divider.width) <= maxWidth,"""),
    ("the geometry's numbers need not be finite", STROKE,
     r"""        guard numbers.allSatisfy(\.isFinite), g.window.width > 0, g.window.height > 0,""",
     r"""        guard true, g.window.width > 0, g.window.height > 0,"""),
    ("a negative minimum is verified", STROKE,
     r"""              g.minValue >= 0, g.minValue < g.maxValue, g.value >= g.minValue - 0.5, g.value <= g.maxValue + 0.5,""",
     r"""              true, g.minValue < g.maxValue, g.value >= g.minValue - 0.5, g.value <= g.maxValue + 0.5,"""),
    ("a range that cannot move is verified", STROKE,
     r"""              g.minValue >= 0, g.minValue < g.maxValue, g.value >= g.minValue - 0.5, g.value <= g.maxValue + 0.5,""",
     r"""              g.minValue >= 0, g.minValue <= g.maxValue, g.value >= g.minValue - 0.5, g.value <= g.maxValue + 0.5,"""),
    ("a value below its range is verified", STROKE,
     r"""              g.minValue >= 0, g.minValue < g.maxValue, g.value >= g.minValue - 0.5, g.value <= g.maxValue + 0.5,""",
     r"""              g.minValue >= 0, g.minValue < g.maxValue, true, g.value <= g.maxValue + 0.5,"""),
    ("a value above its range is verified", STROKE,
     r"""              g.minValue >= 0, g.minValue < g.maxValue, g.value >= g.minValue - 0.5, g.value <= g.maxValue + 0.5,""",
     r"""              g.minValue >= 0, g.minValue < g.maxValue, g.value >= g.minValue - 0.5, true,"""),
    ("a grab off the bar is verified", STROKE,
     r"""              g.divider.contains(g.grab) else { return false }""",
     r"""              true else { return false }"""),
    ("the sidebar's width need not match its value", STROKE,
     r"""        return sidebar.width > 0 && abs(Double(sidebar.width) - g.value) <= tolerance""",
     r"""        return sidebar.width > 0 && true"""),
    ("the sidebar need not start at the window's edge", STROKE,
     r"""            && abs(Double(sidebar.minX - g.window.minX)) <= tolerance""",
     r"""            && true"""),
    ("the sidebar need not end at the bar", STROKE,
     r"""            && abs(Double(sidebar.maxX - g.divider.midX)) <= tolerance""",
     r"""            && true"""),
    ("a short sidebar is verified", STROKE,
     r"""            && Double(sidebar.height) >= minHeightShare * Double(g.window.height)""",
     r"""            && true"""),
    ("a sidebar outside the window is verified", STROKE,
     r"""            && g.window.insetBy(dx: -1, dy: -1).contains(sidebar)""",
     r"""            && true"""),
    ("the sidebar slack is too loose", STROKE,
     r"""    static let tolerance = 4.0""",
     r"""    static let tolerance = 1000.0"""),
    ("the sidebar slack is zero", STROKE,
     r"""    static let tolerance = 4.0""",
     r"""    static let tolerance = 0.0"""),

    # What the descriptor publishes.
    ("normalization does not round", STROKE,
     r"""        func r(_ v: CGFloat) -> Double { (Double(v) * 10_000).rounded() / 10_000 }""",
     r"""        func r(_ v: CGFloat) -> Double { Double(v) }"""),
    ("normalization ignores the window's origin", STROKE,
     r"""        return (r((g.divider.minX - w.minX) / w.width), r((g.divider.minY - w.minY) / w.height),""",
     r"""        return (r(g.divider.minX / w.width), r(g.divider.minY / w.height),"""),
    ("normalization swaps the window's width and height", STROKE,
     r"""                r(g.divider.width / w.width), r(g.divider.height / w.height))""",
     r"""                r(g.divider.width / w.height), r(g.divider.height / w.width))"""),

    # Where the pointer goes.
    ("a pointer accepts a delta beyond one window", STROKE,
     r"""        guard delta.isFinite, abs(delta) <= 1 else { return nil }""",
     r"""        guard delta.isFinite, abs(delta) <= 2 else { return nil }"""),
    ("the pointer delta is in points", STROKE,
     r"""        let wanted = delta * Double(g.window.width)""",
     r"""        let wanted = delta"""),
    ("the pointer is not clamped to the divider's minimum", STROKE,
     r"""        let moved = min(max(wanted, g.minValue - g.value), g.maxValue - g.value)""",
     r"""        let moved = min(wanted, g.maxValue - g.value)"""),
    ("the pointer is not clamped to the divider's maximum", STROKE,
     r"""        let moved = min(max(wanted, g.minValue - g.value), g.maxValue - g.value)""",
     r"""        let moved = max(wanted, g.minValue - g.value)"""),
    ("the pointer may leave the window's left edge", STROKE,
     r"""        return min(max(x, Double(g.window.minX) + 1), Double(g.window.maxX) - 1)""",
     r"""        return min(max(x, Double(g.window.minX)), Double(g.window.maxX) - 1)"""),
    ("the pointer may leave the window's right edge", STROKE,
     r"""        return min(max(x, Double(g.window.minX) + 1), Double(g.window.maxX) - 1)""",
     r"""        return min(max(x, Double(g.window.minX) + 1), Double(g.window.maxX))"""),
    ("the corridor has no left padding", STROKE,
     r"""        return CGRect(x: low - 2, y: Double(g.grab.y) - 2, width: high - low + 4, height: 4)""",
     r"""        return CGRect(x: low - 1, y: Double(g.grab.y) - 2, width: high - low + 4, height: 4)"""),
    ("the corridor has no right padding", STROKE,
     r"""        return CGRect(x: low - 2, y: Double(g.grab.y) - 2, width: high - low + 4, height: 4)""",
     r"""        return CGRect(x: low - 2, y: Double(g.grab.y) - 2, width: high - low + 2, height: 4)"""),
    ("the corridor is off the grab row", STROKE,
     r"""        return CGRect(x: low - 2, y: Double(g.grab.y) - 2, width: high - low + 4, height: 4)""",
     r"""        return CGRect(x: low - 2, y: Double(g.grab.y), width: high - low + 4, height: 4)"""),

    # What a step may begin, continue, or end.
    ("a malformed drag step is accepted", STROKE,
     r"""        guard drag.isValid, let descriptor, descriptor.isValid, drag.token == descriptor.token else { return [] }""",
     r"""        guard let descriptor, descriptor.isValid, drag.token == descriptor.token else { return [] }"""),
    ("an invalid descriptor is accepted", STROKE,
     r"""        guard drag.isValid, let descriptor, descriptor.isValid, drag.token == descriptor.token else { return [] }""",
     r"""        guard drag.isValid, let descriptor, drag.token == descriptor.token else { return [] }"""),
    ("a stale descriptor token is accepted", STROKE,
     r"""        guard drag.isValid, let descriptor, descriptor.isValid, drag.token == descriptor.token else { return [] }""",
     r"""        guard drag.isValid, let descriptor, descriptor.isValid, true else { return [] }"""),
    ("a repeated begin for the same stroke is taken", STROKE,
     r"""            if active?.stroke == drag.stroke { return [] }""",
     r"""            if false { return [] }"""),
    ("a new begin does not release the old stroke", STROKE,
     "            steps += abort(restore: false)\n",
     ""),
    ("a new begin restores the old stroke before releasing it", STROKE,
     r"""            steps += abort(restore: false)""",
     r"""            steps += abort(restore: true)"""),
    ("an anchor right of the rectangle is accepted", STROKE,
     r"""                  drag.x >= descriptor.x - t, drag.x < descriptor.x + descriptor.width + t,""",
     r"""                  drag.x >= descriptor.x - t, drag.x < descriptor.x + descriptor.width + 0.1,"""),
    ("an anchor left of the rectangle is accepted", STROKE,
     r"""                  drag.x >= descriptor.x - t, drag.x < descriptor.x + descriptor.width + t,""",
     r"""                  drag.x >= descriptor.x - 0.1, drag.x < descriptor.x + descriptor.width + t,"""),
    ("an anchor above the rectangle is accepted", STROKE,
     r"""                  drag.y >= descriptor.y - t, drag.y < descriptor.y + descriptor.height + t else { return steps }""",
     r"""                  drag.y >= descriptor.y - 0.1, drag.y < descriptor.y + descriptor.height + t else { return steps }"""),
    ("an anchor below the rectangle is accepted", STROKE,
     r"""                  drag.y >= descriptor.y - t, drag.y < descriptor.y + descriptor.height + t else { return steps }""",
     r"""                  drag.y >= descriptor.y - t, drag.y < descriptor.y + descriptor.height + 0.1 else { return steps }"""),
    ("the anchor slack is zero", STROKE,
     r"""    static let anchorTolerance = 1e-6""",
     r"""    static let anchorTolerance = 0.0"""),
    ("the anchor slack is too wide", STROKE,
     r"""    static let anchorTolerance = 1e-6""",
     r"""    static let anchorTolerance = 0.01"""),
    ("unverified geometry is accepted", STROKE,
     r"""            guard let geometry, ScopedDividerRules.verified(geometry),""",
     r"""            guard let geometry, geometry.window.width > 0,"""),
    ("a step from another stroke is taken", STROKE,
     r"""        guard var current = active, current.stroke == drag.stroke,
              current.anchorX == drag.x, current.anchorY == drag.y else { return steps }""",
     r"""        guard var current = active,
              current.anchorX == drag.x, current.anchorY == drag.y else { return steps }"""),
    ("a step with a moved x anchor is taken", STROKE,
     r"""        guard var current = active, current.stroke == drag.stroke,
              current.anchorX == drag.x, current.anchorY == drag.y else { return steps }""",
     r"""        guard var current = active, current.stroke == drag.stroke,
              current.anchorY == drag.y else { return steps }"""),
    ("a step with a moved y anchor is taken", STROKE,
     r"""        guard var current = active, current.stroke == drag.stroke,
              current.anchorX == drag.x, current.anchorY == drag.y else { return steps }""",
     r"""        guard var current = active, current.stroke == drag.stroke,
              current.anchorX == drag.x else { return steps }"""),
    ("a step after the deadline is taken", STROKE,
     r"""        if expired(now: now) { return steps + abort(restore: false) }""",
     r"""        if now < 0 { return steps + abort(restore: false) }"""),
    ("a late step restores instead of releasing where it is", STROKE,
     r"""        if expired(now: now) { return steps + abort(restore: false) }""",
     r"""        if expired(now: now) { return steps + abort(restore: true) }"""),
    ("the step timeout is longer", STROKE,
     r"""    static let stepTimeout: TimeInterval = 1.0""",
     r"""    static let stepTimeout: TimeInterval = 2.0"""),
    ("the step timeout is shorter", STROKE,
     r"""    static let stepTimeout: TimeInterval = 1.0""",
     r"""    static let stepTimeout: TimeInterval = 0.5"""),
    ("a stroke never expires by age", STROKE,
     r"""        return now - current.lastStep > ScopedDividerRules.stepTimeout || now - current.began > ScopedDividerRules.maxStroke
            || now < current.lastStep""",
     r"""        return now - current.lastStep > ScopedDividerRules.stepTimeout
            || now < current.lastStep"""),
    ("a stroke never expires when the clock goes back", STROKE,
     r"""        return now - current.lastStep > ScopedDividerRules.stepTimeout || now - current.began > ScopedDividerRules.maxStroke
            || now < current.lastStep""",
     r"""        return now - current.lastStep > ScopedDividerRules.stepTimeout || now - current.began > ScopedDividerRules.maxStroke"""),
    ("a move does not refresh the stroke's step time", STROKE,
     r"""        current.lastStep = now""",
     r"""        _ = now"""),
    ("cancel releases without dragging back", STROKE,
     r"""        if drag.phase == .cancel {
            return steps + abort(restore: true)
        }""",
     r"""        if drag.phase == .cancel {
            return steps + abort(restore: false)
        }"""),
    ("cancel leaves the stroke open", STROKE,
     r"""        if drag.phase == .cancel {
            return steps + abort(restore: true)
        }""",
     r"""        if drag.phase == .cancel {
            return steps
        }"""),
    ("the press slop is too small", STROKE,
     r"""    static let pressSlop = 2.0""",
     r"""    static let pressSlop = 1.0"""),
    ("the press slop is too large", STROKE,
     r"""    static let pressSlop = 2.0""",
     r"""    static let pressSlop = 3.0"""),
    ("a pressed stroke presses again on every move", STROKE,
     r"""            if !current.pressed, abs(x - Double(grab.x)) >= ScopedDividerRules.pressSlop {""",
     r"""            if abs(x - Double(grab.x)) >= ScopedDividerRules.pressSlop {"""),
    ("a leftward drag never presses", STROKE,
     r"""            if !current.pressed, abs(x - Double(grab.x)) >= ScopedDividerRules.pressSlop {""",
     r"""            if !current.pressed, x - Double(grab.x) >= ScopedDividerRules.pressSlop {"""),
    ("a press does not mark the stroke pressed", STROKE,
     r"""                current.pressed = true""",
     r"""                current.pressed = false"""),
    ("an unpressed stroke drags before the slop", STROKE,
     r"""            if current.pressed, x != current.lastX {""",
     r"""            if x != current.lastX {"""),
    ("a move to the same x drags again", STROKE,
     r"""            if current.pressed, x != current.lastX {""",
     r"""            if current.pressed {"""),
    ("a move does not remember its last x", STROKE,
     r"""                current.lastX = x""",
     r"""                _ = x"""),
    ("end does not release a pressed stroke", STROKE,
     r"""            if current.pressed { steps.append(.up(CGPoint(x: current.lastX, y: grab.y))) }""",
     r"""            if current.pressed { }"""),
    ("end releases an unpressed stroke", STROKE,
     r"""            if current.pressed { steps.append(.up(CGPoint(x: current.lastX, y: grab.y))) }""",
     r"""            if true { steps.append(.up(CGPoint(x: current.lastX, y: grab.y))) }"""),
    ("end leaves the stroke active", STROKE,
     r"""            if current.pressed { steps.append(.up(CGPoint(x: current.lastX, y: grab.y))) }
            active = nil""",
     r"""            if current.pressed { steps.append(.up(CGPoint(x: current.lastX, y: grab.y))) }
            _ = current"""),
    ("a continuing step drops its state", STROKE,
     r"""        } else {
            active = current
        }""",
     r"""        } else {
        }"""),
    ("abort releases a stroke whose button never went down", STROKE,
     r"""        guard let current = active else { return [] }
        active = nil
        guard current.pressed else { return [] }""",
     r"""        guard let current = active else { return [] }
        active = nil"""),
    ("abort leaves the stroke active", STROKE,
     r"""        guard let current = active else { return [] }
        active = nil""",
     r"""        guard let current = active else { return [] }"""),
    ("cancel drags back even when it is already at the grab point", STROKE,
     r"""        if restore, current.lastX != Double(grab.x) { return [.drag(grab), .up(grab)] }""",
     r"""        if restore { return [.drag(grab), .up(grab)] }"""),
    ("abort releases at the grab point rather than where the pointer is", STROKE,
     r"""        return [.up(CGPoint(x: current.lastX, y: grab.y))]""",
     r"""        return [.up(CGPoint(x: grab.x, y: grab.y))]"""),

    # The live sink's pointer order.
    ("the pointer move runs after renew", STROKE,
     r"""        move()
        renew()""",
     r"""        renew()
        move()"""),
    ("the pointer move is not renewed", STROKE,
     r"""        move()
        renew()""",
     r"""        move()"""),
    ("renew is called without the pointer move", STROKE,
     r"""        move()
        renew()""",
     r"""        renew()"""),
]


def run_in(exe, cwd):
    """Runs `exe` with `cwd`; returns (status, output)."""
    ran = subprocess.run([exe], cwd=cwd, capture_output=True, text=True, timeout=300)
    return ran.returncode, ran.stdout + ran.stderr


caught = 0
for index, (name, rel, old, new) in enumerate(MUTANTS, 1):
    label = f"m{index:02d} {name}"
    source = open(os.path.join(ROOT, rel)).read()
    if source.count(old) != 1:
        print(f"NOT APPLIED {label}: the text to change occurs {source.count(old)} times", flush=True)
        continue
    folder = os.path.join(OUT, f"m{index:02d}")
    shutil.rmtree(folder, ignore_errors=True)
    os.makedirs(folder, exist_ok=True)
    exe = os.path.join(folder, "check")
    ok, log = module.build(CHECK, ROOT, exe, {rel: source.replace(old, new)})
    if not ok:
        print(f"DOES NOT COMPILE {label}: {log[:400]}", flush=True)
        continue
    status, output = run_in(exe, folder)
    failed = [line[5:] for line in output.splitlines() if line.startswith("FAIL")]
    hit = status != 0
    caught += hit
    crash = f" (crashed: exit {status})" if status < 0 else ""
    print(f"{'caught' if hit else 'MISSED'} {label}: {len(failed)} failing{crash}"
          f"{', e.g. ' + failed[0][:110] if failed else ''}", flush=True)
print(f"{caught} of {len(MUTANTS)} mutants caught")
sys.exit(0 if caught == len(MUTANTS) else 1)
