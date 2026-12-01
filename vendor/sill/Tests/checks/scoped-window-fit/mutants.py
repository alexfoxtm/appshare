"""Mutants of ScopedWindowFit.swift: each changes the fit in one place and must fail the check.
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
    ("only the width grows", E,
     "height: viewport.height * minimumLayoutWidth / viewport.width",
     "height: viewport.height"),
    ("the display cap is skipped", E,
     "        return ViewportBounds.fitting(logical, within: area)\n",
     "        return logical\n"),
], sys.argv[1])
sys.exit(0 if ok else 1)
