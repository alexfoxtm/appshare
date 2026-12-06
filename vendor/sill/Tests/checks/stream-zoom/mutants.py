"""Mutants of StreamZoom.swift (iOSClient): each changes it in one place and must make the check (main.swift)
fail. Z1-Z7 are the pull request's own (#196, addhumal), on the zoom's arithmetic. usage: mutants.py"""
import os, subprocess, sys
SP = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(SP, "..", "..", ".."))   # the repository
OUT = os.path.join(ROOT, ".build", "checks", "stream-zoom")
os.makedirs(OUT, exist_ok=True)
SRC = os.path.join(ROOT, "iOSClient/StreamZoom.swift")
orig = open(SRC).read()
MUTANTS = [
    # The zoom.
    ("Z1 at most 4× instead of 5×", "static let maxScale: CGFloat = 5", "static let maxScale: CGFloat = 4"),
    ("Z2 a slight pinch out snaps back to the whole picture (under 1.6×)", "if nextScale <= low + 0.001 { nextScale = low }", "if nextScale <= low * 1.6 { nextScale = low }"),
    ("Z3 a pinch step ignores the midpoint (no anchor)", "let rawX = (to.x - cx) - (from.x - cx - offset.width) * ratio",
     "let rawX = offset.width * ratio"),
    ("Z4 the offset not kept inside the picture across", "width: min(edge.width, max(-edge.width, rawX)),", "width: rawX,"),
    ("Z5 the offset not kept inside the picture down", "height: min(edge.height, max(-edge.height, rawY))\n        )", "height: rawY\n        )"),
    ("Z6 a touch mapped back without the offset", "x: cx + (point.x - cx - offset.width) / s,", "x: cx + (point.x - cx) / s,"),
    ("Z7 a scroll's movement multiplied by the zoom", "CGPoint(x: delta.x / s, y: delta.y / s)", "CGPoint(x: delta.x * s, y: delta.y * s)"),
    ("Z8 zoomedPoint without the offset", "return CGPoint(x: cx + (point.x - cx) * scale + offset.width,", "return CGPoint(x: cx + (point.x - cx) * scale,"),
    ("Z9 the whole picture keeps the offset (off-centre)", "    mutating func reset() {\n        scale = floor(in: pane)\n        offset = .zero\n    }",
     "    mutating func reset() {\n        scale = floor(in: pane)\n    }"),
    ("Z10 the lift's settle always gives the floor", "if scale < low * Self.wholeBelow { settleInside(scale: low, in: pane) }", "settleInside(scale: low, in: pane)"),
    ("Z11 the lift's settle never does", "if scale < low * Self.wholeBelow { settleInside(scale: low, in: pane) }", "_ = low"),
    ("Z12 the settle's band 1.2 (a slight pinch out from 1.15× snaps)", "static let wholeBelow: CGFloat = 1.02", "static let wholeBelow: CGFloat = 1.2"),
    ("Z13 another pane resets the zoom", "        guard pane != size else { return }\n",
     "        guard pane != size else { return }\n        reset(); return\n"),
    ("Z14 another pane keeps the offset as it was (another point at the middle)", "offset.width * size.width / pane.width", "offset.width"),
    ("Z15 the visible part as big as the pane", "return CGRect(x: origin.x, y: origin.y, width: size.width / s, height: size.height / s)",
     "return CGRect(x: origin.x, y: origin.y, width: size.width, height: size.height)"),
    # Fill and Fit, and the pan kept against the picture.
    ("F1 the pan kept against the pane (a zoomed letterboxed picture pulls a bar in)",
     "return CGSize(width: max(0, (shown.width * scale - size.width) / 2),\n                      height: max(0, (shown.height * scale - size.height) / 2))",
     "return CGSize(width: size.width * (scale - 1) / 2,\n                      height: size.height * (scale - 1) / 2)"),
    ("F2 Fill never covers (its floor is Fit's)", "framing == .fill ? Self.coverScale(picture: picture, pane: size) : Self.minScale", "Self.minScale"),
    ("F3 the cover scale fits instead of covering",
     "return max(minScale, max(size.width / (picture.width * fit), size.height / (picture.height * fit)))",
     "return max(minScale, min(size.width / (picture.width * fit), size.height / (picture.height * fit)))"),
    ("F4 Fill's ceiling is Fit's 5×", "var nextScale = min(low * Self.maxScale, max(low, oldScale * factor))",
     "var nextScale = min(Self.maxScale, max(low, oldScale * factor))"),
    ("F5 Fill's floor recentres every step (two fingers cannot pan the cropped picture)",
     "if nextScale <= low + 0.001 { nextScale = low }", "if nextScale <= low + 0.001 { reset(); return }"),
    ("F6 the toggle keeps the old zoom", "        framing = next\n        reset()", "        framing = next"),
    ("F7 the lift recentres a picture panned at Fill's floor",
     "if scale < low * Self.wholeBelow { settleInside(scale: low, in: pane) }", "if scale < low * Self.wholeBelow { reset() }"),
    ("F8 a turn or fold keeps the old pane's scale", "settleInside(scale: ratio * floor(in: size), in: size)", "settleInside(scale: scale, in: size)"),
    ("F9 a new picture shape is not taken", "        picture = next\n", ""),
    # The stroke.
    ("S1 two fingers on a zoomed picture not the picture's at once", "            if owner == .undecided, zoom.isZoomed, panZoomedPicture { owner = .picture }\n", ""),
    ("S2 the pan's start always the Mac's (a pinch whose midpoint moved scrolls)",
     "                if spacing > travel {\n                    owner = .picture\n                    return\n                }\n", ""),
    ("S3 a pinch judged by its spacing alone (a drifting scroll zooms)", "guard spacing >= Self.pinchTravel, spacing > travel else { return false }",
     "guard spacing >= Self.pinchTravel else { return false }"),
    ("S4 every two-finger move a pinch (no travel to make one)", "static let pinchTravel: CGFloat = 12", "static let pinchTravel: CGFloat = 0"),
    ("S5 no catch-up from where the fingers landed", "owner = .picture   // a pinch: caught up from where the pair landed (pairLast == pairFrom)",
     "owner = .picture; pairLast = [a, b]; return false"),
    ("S6 a pinch's finger lifting gives the stroke back (the other one can scroll the Mac)",
     "                pairLast = []\n                if owner == .picture, at.count == 2 { formPair() }",
     "                pairLast = []\n                owner = .undecided"),
    ("S7 three fingers leave the zoom a pinch made", "            zoom = before\n            return true", "            return false"),
    ("S8 three fingers put back a zoom something else changed", "guard was == .picture, let before, let made, zoom == made, before != zoom else { return false }",
     "guard was == .picture, let before, before != zoom else { return false }"),
    ("S9 a stroke never ends (the next starts with its owner)", "            let ended = owner\n            self = Stroke()\n",
     "            let ended = owner\n"),
    ("S10 no settle at a picture stroke's end", "            let before = zoom\n            zoom.settle()\n            return zoom != before",
     "            return false"),
    ("S11 the picture's stroke scrolls the Mac too", "var scrollsMac: Bool { owner == .mac || owner == .none }", "var scrollsMac: Bool { owner != .gesture }"),
    ("S12 a pan with no finger seen leaves the Mac's owner behind", "            guard owner == .undecided else { return }\n            if pair.count == 2",
     "            guard owner == .undecided || owner == .none else { return }\n            if pair.count == 2"),
    ("S13 a tie at the pan's start the picture's", "                if spacing > travel {", "                if spacing >= travel {"),
    ("S14 a Mac's stroke joined by a second finger makes the pair (a scroll that spreads zooms)",
     "guard owner == .undecided || owner == .picture, pair.count < 2, at.count == 2 else { return }",
     "guard pair.count < 2, at.count == 2 else { return }; if owner == .mac { owner = .picture }"),
    ("S15 one of a pair lifting and another landing: no new pair", "                if owner == .picture, at.count == 2 { formPair() }\n", ""),
]
caught = 0
for name, old, new in MUTANTS:
    if orig.count(old) != 1:
        print(f"{name}: NOT APPLIED (pattern found {orig.count(old)} times)"); continue
    src = os.path.join(OUT, "StreamZoom.swift")
    open(src, "w").write(orig.replace(old, new, 1))
    exe = os.path.join(OUT, "mutant")
    if os.path.exists(exe): os.remove(exe)
    c = subprocess.run(["swiftc", "-O", src, os.path.join(SP, "main.swift"), "-o", exe], capture_output=True, text=True)
    if c.returncode != 0:
        print(f"{name}: did not compile: {c.stderr.strip().splitlines()[0] if c.stderr.strip() else ''}"); continue
    r = subprocess.run([exe], capture_output=True, text=True, timeout=600)
    failed = [l for l in r.stdout.splitlines() if l.startswith("FAIL")]
    if r.returncode != 0:
        caught += 1
        print(f"{name}: caught ({len(failed)} FAIL lines; first: {failed[0][:150] if failed else ''})")
    else:
        print(f"{name}: SURVIVED")
print(f"{caught} of {len(MUTANTS)} mutants caught")
sys.exit(0 if caught == len(MUTANTS) else 1)
