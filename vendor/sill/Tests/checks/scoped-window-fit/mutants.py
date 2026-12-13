"""Mutants of ScopedWindowFit.swift: each changes the fit in one place and must fail the check.

`size` returns nil. A mutant that makes it return a rectangle again must fail. Hunks that named
the removed floor formula are rewritten against that return. The band, the log line and the scale
text stay, and their mutants stay with them.
usage: mutants.py ROOT"""
import os, sys
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import module
E = "Sources/SillHost/ScopedWindowFit.swift"
ok = module.mutate("scoped-window-fit", [
    ("desktop layout always on", E,
     "        desktopLayout && !terminalSession\n",
     "        true && !terminalSession\n"),
    ("desktop layout never on", E,
     "        desktopLayout && !terminalSession\n",
     "        false && !terminalSession\n"),
    ("terminal sessions take the floor too", E,
     "!terminalSession",
     "true"),
    ("the exemption is inverted", E,
     "!terminalSession",
     "terminalSession"),
    ("phones take the floor", E,
     "width >= tabletMinimumWidth && ",
     ""),
    ("the tablet band starts at 0", E,
     "static let tabletMinimumWidth: Double = 600",
     "static let tabletMinimumWidth: Double = 0"),
    ("the tablet band starts at 800, so a Fold misses it", E,
     "static let tabletMinimumWidth: Double = 600",
     "static let tabletMinimumWidth: Double = 800"),
    ("the floor is the 768 breakpoint", E,
     "static let minimumLayoutWidth: Double = 1024",
     "static let minimumLayoutWidth: Double = 768"),
    ("the floor is 1280", E,
     "static let minimumLayoutWidth: Double = 1024",
     "static let minimumLayoutWidth: Double = 1280"),
    ("size asks for a rectangle again", E,
     "        return nil",
     "        return CGSize(width: 1024, height: 977)"),
    ("size returns the 1:1 fit again", E,
     ["for _: Viewport, within _: CGSize",
      "        return nil"],
     ["for viewport: Viewport, within area: CGSize",
      "        return ViewportBounds.sharedWindowSize(viewport, within: area)"]),
    ("size raises a tablet to the floor again", E,
     "static func size(for _: Viewport, within _: CGSize, terminalSession _: Bool,\n                     desktopLayout _: Bool = true) -> CGSize? {\n        return nil\n    }",
     "static func size(for viewport: Viewport, within area: CGSize, terminalSession terminal: Bool,\n                     desktopLayout desktop: Bool = true) -> CGSize? {\n        if raisesToFloor(width: viewport.width, desktopLayout: desktop, terminalSession: terminal), viewport.width > 0 {\n            let logical = CGSize(width: minimumLayoutWidth, height: viewport.height * minimumLayoutWidth / viewport.width)\n            return ViewportBounds.fitting(logical, within: area)\n        }\n        return ViewportBounds.sharedWindowSize(viewport, within: area)\n    }"),
    ("the log scale is always 1", E,
     "asked.width / viewport.width",
     "viewport.width / viewport.width"),
    ("a bad scale prints as one", E,
     'return "0.00"',
     'return "1.00"'),
    ("the scale drops a leading zero", E,
     '"%02d"',
     '"%d"'),
    ("the scale truncates instead of rounding", E,
     "Int((scale * 100).rounded())",
     "Int(scale * 100)"),
], sys.argv[1])
sys.exit(0 if ok else 1)
